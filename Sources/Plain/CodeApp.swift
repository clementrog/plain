import AppKit

/// VS Code and Cursor, which take the same extensions. Plain's, `Resources/vscode`, puts "Open in Plain" in their
/// palette: this puts it in and takes it out. Settings > Apps and `Plain --add-to-vscode` come here. Off the main
/// thread: it starts the editor's own command line tool, which opens no window and asks for no account.
enum CodeApp: String {
    case vscode, cursor

    typealias Answer = RexPlugin.Answer

    /// The extension's publisher and name, in package.json.
    private static let id = "clementrog.plain"

    var name: String { self == .vscode ? "VS Code" : "Cursor" }
    private var tool: String { self == .vscode ? "code" : "cursor" }
    private var extensions: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(self == .vscode ? ".vscode/extensions" : ".cursor/extensions")
    }

    /// Where the app is, nil when it is not on this Mac. Looked for first where it usually is: macOS may not know yet
    /// of one that was just copied there.
    var place: URL? {
        let file = self == .vscode ? "Visual Studio Code.app" : "Cursor.app"
        let own = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/" + file)
        // The checks: only what their made-up home has.
        let usual = Self.isDev ? [own] : [URL(fileURLWithPath: "/Applications/" + file), own]
        if let app = usual.first(where: { FileManager.default.fileExists(atPath: $0.path) }) { return app }
        return Self.isDev ? nil
            : NSWorkspace.shared.urlForApplication(withBundleIdentifier: self == .vscode ? "com.microsoft.VSCode" : "com.todesktop.230313mzl4w4u92")
    }

    var isAdded: Bool { installed != nil }

    /// The folder of Plain's extension, as the app's own list of them has it.
    private var installed: URL? {
        guard let data = try? Data(contentsOf: extensions.appendingPathComponent("extensions.json")),
              let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]],
              let mine = list.first(where: { (($0["identifier"] as? [String: Any])?["id"] as? String)?.lowercased() == Self.id }) else { return nil }
        return extensions.appendingPathComponent(mine["relativeLocation"] as? String ?? "?")
    }

    /// `Plain --add-to-vscode`, `--remove-from-vscode`, `--add-to-cursor` and `--remove-from-cursor`.
    static func run(_ flag: String) -> Int32? {
        for app in [CodeApp.vscode, .cursor] {
            if flag == "--add-to-\(app.rawValue)" { return said(app.add()) }
            if flag == "--remove-from-\(app.rawValue)" { return said(app.remove()) }
        }
        return nil
    }

    static func said(_ answer: Answer) -> Int32 {
        print("\(answer.title). \(answer.words)")
        return answer.done ? 0 : 1
    }

    // MARK: Adding

    func add() -> Answer {
        if let refusal { return refusal }
        guard let place else { return Self.refused("\(name) is not on this Mac", "Put \(name) in your Applications folder, then add Plain again.") }
        guard showsPictures(place) else { return Self.refused("\(name) is too old for Plain", "Update it, then add Plain again.") }
        guard let app = Self.plain else { return Self.notInstalled }
        guard let shipped = Bundle.main.resourceURL?.appendingPathComponent("vscode"),
              let code = try? String(contentsOf: shipped.appendingPathComponent("extension.js"), encoding: .utf8),
              let manifest = try? String(contentsOf: shipped.appendingPathComponent("package.json"), encoding: .utf8),
              let quoted = try? JSONEncoder().encode(app) else {
            return Self.refused("Plain is incomplete", "Its extension is missing. Download Plain again.")
        }
        // They refuse a version that is not three numbers, and Plain's may be two: 0.16 goes in as 0.16.0.
        let own = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
        let version = own.split(separator: ".").count == 2 ? own + ".0" : own
        let files = ["extension.js": code.replacingOccurrences(of: "\"@PLAIN@\"", with: String(decoding: quoted, as: UTF8.self)),
                     "package.json": manifest.replacingOccurrences(of: "\"version\": \"0.0.0\"", with: "\"version\": \"\(version)\"")]
        let old = installed
        let how = "On a Markdown file, press ⇧⌘P and choose Open in Plain."
        if let old, old.lastPathComponent.hasSuffix("-" + version),
           (try? String(contentsOf: old.appendingPathComponent("extension.js"), encoding: .utf8)) == files["extension.js"] {
            return Answer(done: true, title: "Plain is already in \(name)", words: how)
        }

        // An extension in one file is a zip, with everything in a folder of that name.
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("plain-extension-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        let folder = work.appendingPathComponent("extension"), packed = work.appendingPathComponent("plain.vsix")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for (name, text) in files { try Data(text.utf8).write(to: folder.appendingPathComponent(name)) }
        } catch {
            return Self.refused("Nothing was changed", "Plain could not write its extension: \(error.localizedDescription)")
        }
        let zipped = Command(tool: "/usr/bin/ditto", arguments: ["-c", "-k", "--norsrc", "--keepParent", folder.path, packed.path]).run()
        guard zipped.status == 0 else { return Self.refused("Nothing was changed", "Plain could not pack its extension.") }
        let result = call(place, ["--install-extension", packed.path, "--force"])
        guard result.status == 0, isAdded else { return Self.refused("Plain is not in \(name)", why(result)) }
        return Answer(done: true, title: old == nil ? "Plain is in \(name)" : "Plain's extension in \(name) is up to date", words: how)
    }

    /// Whether its terminal takes the pictures Plain's page is made of. That came with VS Code 1.110. Cursor has
    /// numbers of its own, and the one it gives for VS Code is not that of its terminal: the part that draws tells.
    private func showsPictures(_ app: URL) -> Bool {
        if self == .vscode {
            let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
            return (info?["CFBundleShortVersionString"] as? String ?? "0").compare("1.110", options: .numeric) != .orderedAscending
        }
        let part = app.appendingPathComponent("Contents/Resources/app/node_modules/@xterm/addon-image/package.json")
        guard let data = try? Data(contentsOf: part), let version = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["version"] as? String else {
            // Packed another way one day: newer than all those that are too old.
            return true
        }
        return version.compare("0.10.0-beta.167", options: .numeric) != .orderedAscending
    }

    // MARK: Removing

    func remove() -> Answer {
        if let refusal { return refusal }
        guard let old = installed else { return Answer(done: true, title: "Plain is not in \(name)", words: "Nothing was changed.") }
        guard let place else { return Self.refused("\(name) is not on this Mac", "Put \(name) in your Applications folder, then try again.") }
        let result = call(place, ["--uninstall-extension", Self.id])
        guard result.status == 0, !isAdded else { return Self.refused("Plain is still in \(name)", why(result)) }
        // The app forgets the folder, and would only take it away at its next start.
        if old.lastPathComponent.hasPrefix(Self.id + "-") { try? FileManager.default.removeItem(at: old) }
        return Answer(done: true, title: "Plain is out of \(name)", words: "A window that is open now keeps the command until you restart \(name).")
    }

    // MARK: The app's tool

    private func call(_ app: URL, _ arguments: [String]) -> Result {
        Command(tool: app.appendingPathComponent("Contents/Resources/app/bin/\(tool)").path, arguments: arguments).run(timeout: 60)
    }

    /// Its own words, without what its engine notes about itself.
    private func why(_ result: Result) -> String {
        let said = (result.error + "\n" + result.output).split(separator: "\n").first { !$0.hasPrefix("(") }
        return said.map { "\(name) said: \($0)" } ?? "\(name) gave no answer. Try again."
    }

    // MARK: What the `plain` command needs too

    static func refused(_ title: String, _ words: String) -> Answer { Answer(done: false, title: title, words: words) }

    /// This Plain, nil when macOS runs it from a place that will not last.
    static var plain: String? { Bundle.main.executablePath.flatMap { $0.contains("/AppTranslocation/") ? nil : $0 } }
    static let notInstalled = refused("Plain is not installed yet", "Move Plain to your Applications folder, open it from there, then add it again.")

    static var isDev: Bool { Bundle.main.bundleIdentifier != "com.clementrog.plain" }

    /// The checks run Plain Dev: it changes nothing in the real home folder.
    static var isRealHome: Bool {
        let real = String(cString: getpwuid(getuid()).pointee.pw_dir), home = FileManager.default.homeDirectoryForCurrentUser
        return (SeenStore.path(of: home) + "/").hasPrefix(SeenStore.path(of: URL(fileURLWithPath: real)) + "/")
    }

    private var refusal: Answer? {
        Self.isDev && Self.isRealHome ? Self.refused("Plain Dev leaves your own \(name) alone", "Use Plain, or a made-up home.") : nil
    }

    // MARK: Its list

    /// `Plain --list-files folder…`, which the extension asks for its list: the Markdown files of each folder, newest first.
    static func listFiles(_ folders: [String]) -> Int32 {
        print(RexFiles.line(["items": folders.flatMap { RexFiles.items(wrote: [], root: URL(fileURLWithPath: $0), now: Date()) }]))
        return 0
    }
}
