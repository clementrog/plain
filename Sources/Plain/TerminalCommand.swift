import AppKit

/// `plain notes.md` in any terminal: a small script that runs `Plain --here`. This puts it in a folder of the
/// person's PATH and takes it out. Settings > Apps and `Plain --add-command` come here. Off the main thread: it
/// starts their shell, the only one that knows the PATH.
enum TerminalCommand {
    /// How the script starts: any other `plain` is not Plain's.
    private static let mark = "#!/bin/sh\n# Plain in a terminal."

    private static func script(_ app: String) -> String {
        mark + """
         Plain put this file here and replaces it when it changes: Plain --add-command, Plain --remove-command.
        for app in '\(app.replacingOccurrences(of: "'", with: "'\\''"))' /Applications/Plain.app/Contents/MacOS/Plain "$HOME/Applications/Plain.app/Contents/MacOS/Plain"; do
          [ -x "$app" ] && exec "$app" --here "$@"
        done
        echo "Plain is not on this Mac. Put it in the Applications folder, then try again." >&2
        exit 1

        """
    }

    /// Where it may go: the folders people keep commands in, when theirs to write in. Others in a PATH belong to
    /// a program (nvm, rbenv, cargo), which cleans them.
    private static var folders: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [home.appendingPathComponent(".local/bin"), home.appendingPathComponent("bin")]
            // The checks leave this Mac's own alone.
            + (CodeApp.isDev ? [] : [URL(fileURLWithPath: "/opt/homebrew/bin"), URL(fileURLWithPath: "/usr/local/bin")])
    }

    private static func file(in folder: URL) -> URL { folder.appendingPathComponent("plain") }
    private static func isPlains(_ file: URL) -> Bool { (try? String(contentsOf: file, encoding: .utf8))?.hasPrefix(mark) ?? false }
    private static func isThere(_ file: URL) -> Bool {
        var info = stat()
        return lstat(file.path, &info) == 0
    }

    static var isAdded: Bool { folders.contains { isPlains(file(in: $0)) } }

    /// `Plain --add-command` and `Plain --remove-command`.
    static func run(adding: Bool) -> Int32 {
        // A shell that starts here as in a new terminal would wait for this one, which is in use: this process lets go of it.
        let terminal = open("/dev/tty", O_RDWR)
        if terminal >= 0 {
            _ = ioctl(terminal, UInt(TIOCNOTTY))
            close(terminal)
        }
        return CodeApp.said(adding ? add() : remove())
    }

    // MARK: Adding and removing

    static func add() -> RexPlugin.Answer {
        if let refusal { return refusal }
        guard let app = CodeApp.plain else { return CodeApp.notInstalled }
        guard let shell = shell() else {
            return CodeApp.refused("Nothing was changed", "Your shell did not tell Plain its PATH. Try again.")
        }
        let path = shell.path.split(separator: ":").map { URL(fileURLWithPath: String($0)) }
        if let other = path.map(file(in:)).first(where: { isThere($0) && !isPlains($0) }) {
            return CodeApp.refused("You already have another plain command", "It is \(shown(other)). Nothing was changed.")
        }
        if let own = shell.own {
            return CodeApp.refused("Your shell already has a plain of its own", "It is in your shell's settings: \(own). Nothing was changed.")
        }
        let reachable = Set(path.map { SeenStore.path(of: $0) })
        let usable = folders.filter { reachable.contains(SeenStore.path(of: $0)) && access($0.path, W_OK) == 0 }
        guard let folder = usable.first(where: { isPlains(file(in: $0)) }) ?? usable.first else {
            return CodeApp.refused("There is no folder for the plain command", "Make ~/.local/bin, put it in your PATH, then add it again. Nothing was changed.")
        }
        let place = file(in: folder), new = Data(script(app).utf8)
        let how = "In a terminal, type plain and the name of a file. It is \(shown(place))."
        let old = try? Data(contentsOf: place)
        if old == new { return RexPlugin.Answer(done: true, title: "The plain command is already there", words: how) }
        let draft = folder.appendingPathComponent(".plain-\(getpid())")
        defer { unlink(draft.path) }
        do {
            try new.write(to: draft)
            // Not over one that came meanwhile.
            guard chmod(draft.path, 0o755) == 0, renamex_np(draft.path, place.path, UInt32(old == nil ? RENAME_EXCL : 0)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            return CodeApp.refused("Nothing was changed", "Plain could not write \(shown(place)): \(error.localizedDescription)")
        }
        return RexPlugin.Answer(done: true, title: old == nil ? "The plain command is there" : "The plain command is up to date", words: how)
    }

    static func remove() -> RexPlugin.Answer {
        if let refusal { return refusal }
        let mine = folders.map(file(in:)).filter(isPlains)
        if mine.isEmpty { return RexPlugin.Answer(done: true, title: "The plain command is not there", words: "Nothing was changed.") }
        for file in mine where unlink(file.path) != 0 {
            return CodeApp.refused("The plain command is still there", "Plain could not take out \(shown(file)).")
        }
        return RexPlugin.Answer(done: true, title: "The plain command is gone", words: "Nothing else was changed.")
    }

    private static func shown(_ file: URL) -> String { (file.path as NSString).abbreviatingWithTildeInPath }

    private static var refusal: RexPlugin.Answer? {
        CodeApp.isDev && CodeApp.isRealHome ? CodeApp.refused("Plain Dev leaves your own commands alone", "Use Plain, or a made-up home.") : nil
    }

    /// The PATH a new terminal has, and the `plain` the shell has of its own: an alias or a function.
    private static func shell() -> (path: String, own: String?)? {
        let environment = ProcessInfo.processInfo.environment
        let user = getpwuid(getuid()).pointee
        let shell = environment["SHELL"] ?? String(cString: user.pw_shell), name = String(cString: user.pw_name)
        // None of this process's own variables: started in a terminal, it has what that one's shell has already done.
        let answer = Command(tool: "/usr/bin/env", arguments: [
            "-i", "HOME=\(NSHomeDirectory())", "USER=\(name)", "LOGNAME=\(name)", "SHELL=\(shell)", "TERM=xterm-256color", "PATH=/usr/bin:/bin:/usr/sbin:/sbin",
            shell, "-l", "-i", "-c", "printf '\\n@plain@\\n'; /usr/bin/printenv PATH; command -v plain; printf '\\n@plain@\\n'"]).run(timeout: 15)
        // Their shell may say something of its own before and after.
        let parts = answer.output.components(separatedBy: "\n@plain@\n")
        guard parts.count == 3 else { return nil }
        let lines = parts[1].split(separator: "\n").map(String.init)
        guard let path = lines.first else { return nil }
        return (path, lines.dropFirst().first { !$0.hasPrefix("/") })
    }

    // MARK: What it runs

    /// `Plain --here file…`: one file opens in this terminal when it shows pictures. In another, or without one, and
    /// for several files, Plain's window opens them, as `--open` does. With no file, Plain comes forward.
    @MainActor static func here(_ files: [String]) -> Int32 {
        if files.contains(where: { $0.hasPrefix("-") }) {
            Wait.printError("usage: plain [file …]")
            return 2
        }
        if files.isEmpty { return Command(tool: "/usr/bin/open", arguments: ["-a", Bundle.main.bundlePath]).run().status }
        for file in files {
            var isFolder: ObjCBool = false
            let isThere = FileManager.default.fileExists(atPath: file, isDirectory: &isFolder)
            guard isThere, !isFolder.boolValue else {
                Wait.printError("Plain: \(file) \(isThere ? "is a folder. Name a file in it." : "does not exist.")")
                return 1
            }
        }
        return files.count == 1 && showsPictures() ? PaneSession.run(files) : Wait.runOpen(files)
    }

    /// Asked before there is an application in this process, which `--open` must not have.
    private static func showsPictures() -> Bool {
        guard isatty(STDIN_FILENO) == 1 else { return false }
        let errors = dup(STDERR_FILENO)
        defer {
            dup2(errors, STDERR_FILENO)
            close(errors)
        }
        guard PaneTerminal.enter() else { return false }
        defer { PaneTerminal.restore() }
        let pixel = [UInt8](repeating: 255, count: 4)
        let file = PaneScreen.file { write($0, pixel, 4) == 4 }
        defer { if let file { unlink(file) } }
        // From a file, then in the codes themselves, the size of a cell, and the word that all was read.
        PaneTerminal.write((file.map { PaneScreen.send($0, id: 1, width: 1, height: 1, action: "q") } ?? "")
            + PaneScreen.send(pixel, "a=q,i=1,s=1,v=1") + "\u{1B}[16t\u{1B}[5n")
        var said: [PaneInput] = [], reader = PaneReader(), buffer = [UInt8](repeating: 0, count: 4096)
        let patience = Date().addingTimeInterval(3)
        while !said.contains(.ready), patience.timeIntervalSinceNow > 0 {
            var more = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
            guard poll(&more, 1, Int32(max(1, patience.timeIntervalSinceNow * 1000))) > 0 else { continue }
            let count = read(STDIN_FILENO, &buffer, buffer.count)
            guard count > 0 else { break }
            said += reader.read(buffer[..<count])
        }
        guard said.contains(.picture("OK")), let size = PaneTerminal.size() else { return false }
        return size.width > 0 || said.contains { if case .cell = $0 { true } else { false } }
    }
}
