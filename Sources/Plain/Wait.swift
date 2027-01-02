import AppKit
import CryptoKit

/// `Plain --wait file…`: Plain as the editor a terminal tool waits on (`$EDITOR`, `GIT_EDITOR`).
/// `Plain --open file…`: an agent opening docs for him to read; it returns once they are open.
///
/// The command runs in the terminal, outside the app, and never becomes an app itself. It opens the
/// files in the Plain with its own bundle id, the one running or one it launches, through LaunchServices,
/// the way `open -g -a` does: without bringing Plain forward. The app says what it did with each file,
/// and when each tab closes, in distributed notifications named after its bundle id, so Plain Dev and
/// Plain never answer each other. Once every file has its tab, the command brings Plain forward, once,
/// already on the last file's tab. An open that brings the app forward with it raises the tab in front
/// first, before the app has the file, then the new tab over it: Plain moved twice. `--wait` then returns
/// once every one of its tabs is closed, or once that Plain quits; `--open` returns at once.
enum Wait {
    /// The app opened a file in a tab, or refused it. userInfo: `path` and `file`, hashes of the real
    /// path and of the file's device and inode, `pid` of the app, and `tab`, a token for the tab, or
    /// `error`, the message with the file's name as `{file}`. Any process can listen: no path or name
    /// goes out, only what the command, which knows its files, can match.
    static let opened = name("wait.opened")
    /// A tab closed. userInfo: `tab`.
    static let closed = name("wait.closed")
    /// Sent by the command for each tab it waits on. userInfo: `tab`. That tab saves only when asked, so
    /// closing it without a save still calls off git's commit.
    static let waiting = name("wait.waiting")
    /// Sent by the command once it is done: the app gives the front back to `pid`, if it is in front.
    static let giveBack = name("wait.give-back")

    private static func name(_ suffix: String) -> Notification.Name {
        Notification.Name((Bundle.main.bundleIdentifier ?? "Plain") + "." + suffix)
    }

    /// How long the app has to answer for every file, launch included.
    static var answerTime: TimeInterval = 60

    // MARK: In the app

    /// What a file is known by in the notifications: hashes of its real path and of its device and inode.
    static func keys(_ url: URL) -> (path: String, file: String?) {
        let path = FileCodec.resolve(url).path
        var st = stat()
        return (hash(path), stat(path, &st) == 0 ? hash("\(st.st_dev):\(st.st_ino)") : nil)
    }

    private static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// After every open, from Finder, a link or the command: what became of the file.
    static func noteOpened(_ url: URL, document: NSDocument?, error: Error?) {
        let key = keys(url)
        var info: [String: Any] = ["path": key.path, "pid": Int(ProcessInfo.processInfo.processIdentifier)]
        if let file = key.file { info["file"] = file }
        if let document = document as? Document {
            info["tab"] = document.waitToken
        } else {
            // Opened by LaunchServices, the reason ("is not UTF-8 text") is under AppKit's own sentence.
            let error = error as NSError?
            var message: [String] = []
            for part in [error?.localizedDescription, error?.localizedFailureReason,
                         (error?.userInfo[NSUnderlyingErrorKey] as? Error)?.localizedDescription] {
                if let part = part?.trimmingCharacters(in: .whitespaces), !part.isEmpty, !message.contains(part) { message.append(part) }
            }
            // The name goes out as `{file}`, as AppKit quotes it, with and without its extension.
            var text = message.isEmpty ? "Plain could not open {file}." : message.joined(separator: " ")
            let real = FileCodec.resolve(url)
            for name in [real.path, url.path] { text = text.replacingOccurrences(of: name, with: "{file}") }
            for name in Set([real, url].flatMap { [$0.lastPathComponent, $0.deletingPathExtension().lastPathComponent] }) where !name.isEmpty {
                text = text.replacingOccurrences(of: "“\(name)”", with: "“{file}”")
            }
            info["error"] = text
        }
        post(opened, info)
    }

    static func noteClosed(_ document: Document) { post(closed, ["tab": document.waitToken]) }

    /// `waiting`: a command waits on a tab. `giveBack`: the command that opened tabs is done, and the app
    /// that was in front before it comes back, the terminal, unless Plain is no longer in front (someone
    /// went elsewhere meanwhile).
    static func listen() {
        DistributedNotificationCenter.default().addObserver(forName: waiting, object: nil, queue: .main) { note in
            guard let tab = note.userInfo?["tab"] as? String else { return }
            for case let document as Document in NSDocumentController.shared.documents where document.waitToken == tab {
                document.isWaitedOn = true
            }
        }
        DistributedNotificationCenter.default().addObserver(forName: giveBack, object: nil, queue: .main) { note in
            guard NSApp.isActive, let pid = (note.userInfo?["pid"] as? NSNumber)?.int32Value,
                  pid != ProcessInfo.processInfo.processIdentifier,
                  let app = NSRunningApplication(processIdentifier: pid) else { return }
            NSApp.yieldActivation(to: app)
            app.activate()
        }
    }

    private static func post(_ name: Notification.Name, _ info: [String: Any]) {
        DistributedNotificationCenter.default().postNotificationName(name, object: nil, userInfo: info, deliverImmediately: true)
    }

    // MARK: In the terminal

    /// Runs in the terminal process. Never touches NSApplication: this process must not become a
    /// second Plain. Exit 0 once every tab is closed or Plain quits, 1 when a file cannot be opened,
    /// 2 for a wrong call. Ctrl-C stops it and leaves the tabs as they are.
    static func run(_ arguments: [String]) -> Int32 {
        guard !arguments.isEmpty else {
            printError("usage: Plain --wait file [file …]")
            return 2
        }
        guard Bundle.main.bundleIdentifier != nil, Bundle.main.bundlePath.hasSuffix(".app") else {
            printError("Plain: run --wait from the Plain inside Plain.app (Plain.app/Contents/MacOS/Plain).")
            return 2
        }
        // What $EDITOR callers pass exists already (git, Claude Code, Codex). A path that does not
        // is made empty, as `crontab -e` or `vipe` would find it, so it opens as a file.
        var urls: [URL] = []
        for argument in arguments {
            let url = URL(fileURLWithPath: argument)
            let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
            if fd >= 0 { close(fd) } else if errno != EEXIST {
                printError("Plain: cannot make \(url.path): \(String(cString: strerror(errno)))")
                return 1
            }
            urls.append(url)
        }
        start(urls, untilClosed: true)
    }

    /// `Plain --open file…`, for an agent showing him docs on this Mac: the files open in Plain, which
    /// then comes forward once, on the last one. Exit 0 once they are open, 1 when a file does not
    /// exist (nothing is made, Plain is not brought forward) or Plain cannot open it, 2 for a wrong call.
    static func runOpen(_ arguments: [String]) -> Int32 {
        guard !arguments.isEmpty else {
            printError("usage: Plain --open file [file …]")
            return 2
        }
        guard Bundle.main.bundleIdentifier != nil, Bundle.main.bundlePath.hasSuffix(".app") else {
            printError("Plain: run --open from the Plain inside Plain.app (Plain.app/Contents/MacOS/Plain).")
            return 2
        }
        let urls = arguments.map { URL(fileURLWithPath: $0) }
        for url in urls where !FileManager.default.fileExists(atPath: url.path) {
            printError("Plain: \(url.path) does not exist.")
            return 1
        }
        start(urls, untilClosed: false)
    }

    /// Opens the files in the Plain of this bundle id without bringing it forward, and brings it
    /// forward once they all have their tab. Never returns: the waiter exits.
    private static func start(_ urls: [URL], untilClosed: Bool) -> Never {
        let id = Bundle.main.bundleIdentifier ?? ""
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let me = ProcessInfo.processInfo.processIdentifier
        // The Plain of this bundle id that runs, wherever it is; else this one, which LaunchServices
        // starts. LaunchServices never starts a second copy of an app that runs or is starting.
        // Not a pane in a terminal: see PaneSession.run.
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .first { $0.processIdentifier != me && !$0.isTerminated && $0.bundleURL?.pathExtension == "app" }
        let app = running?.bundleURL ?? Bundle.main.bundleURL

        let waiter = Waiter(files: urls, app: app, front: front, untilClosed: untilClosed)
        waiter.listen()
        let quietly = NSWorkspace.OpenConfiguration()
        quietly.activates = false
        NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: quietly) { _, error in
            if let error {
                DispatchQueue.main.async { waiter.finish(1, "Plain: \(error.localizedDescription)") }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + answerTime) { waiter.timeOut() }
        while true { RunLoop.main.run(mode: .default, before: .distantFuture) }
    }

    static func printError(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    /// The files the command waits on, and their tabs once the app has said which.
    private final class Waiter {
        struct File {
            let name: String
            let path: String
            let file: String?
            var tab: String?
        }
        private var files: [File]
        private var closedTabs = Set<String>()
        private let app: URL
        private let front: pid_t?
        private let untilClosed: Bool
        private var pid: pid_t?
        private var exitWatch: DispatchSourceProcess?
        private var broughtForward = false

        init(files urls: [URL], app: URL, front: pid_t?, untilClosed: Bool) {
            self.app = app
            self.front = front
            self.untilClosed = untilClosed
            files = urls.map { url in
                let key = Wait.keys(url)
                return File(name: url.lastPathComponent, path: key.path, file: key.file)
            }
        }

        func listen() {
            let center = DistributedNotificationCenter.default()
            center.addObserver(forName: Wait.opened, object: nil, queue: .main) { [self] note in opened(note.userInfo ?? [:]) }
            center.addObserver(forName: Wait.closed, object: nil, queue: .main) { [self] note in
                guard let tab = note.userInfo?["tab"] as? String else { return }
                closedTabs.insert(tab)
                checkDone()
            }
        }

        /// A file is known by its device and inode, or by its real path: an agent's rename over it, or a
        /// symlink, can change one of them.
        private func opened(_ info: [AnyHashable: Any]) {
            let path = info["path"] as? String, file = info["file"] as? String
            guard let index = files.firstIndex(where: { mine in
                mine.tab == nil && ((file != nil && file == mine.file) || path == mine.path)
            }) else { return }
            let number = (info["pid"] as? Int).map { pid_t($0) }
            if let error = info["error"] as? String {
                // Plain shows the message too, and it waits for a click: Plain comes forward with it.
                bringForward(number, then: 1, "Plain: " + error.replacingOccurrences(of: "{file}", with: files[index].name))
                return
            }
            guard let tab = info["tab"] as? String else { return }
            files[index].tab = tab
            if untilClosed { Wait.post(Wait.waiting, ["tab": tab]) }
            if untilClosed, pid == nil, let number { watch(number) }
            guard files.allSatisfy({ $0.tab != nil }) else { return }
            if untilClosed {
                bringForward(number)
                checkDone()
            } else {
                bringForward(number, then: 0)
            }
        }

        /// Plain comes forward through LaunchServices, as `open -a` brings it, once its tabs are
        /// there: the last file's tab is the one in front. With `then`, the command exits once that is done.
        private func bringForward(_ pid: pid_t?, then status: Int32? = nil, _ message: String? = nil) {
            if broughtForward {
                if let status { finish(status, message) }
                return
            }
            broughtForward = true
            let url = pid.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleURL } ?? app
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
                DispatchQueue.main.async { [self] in
                    if let error, status == nil { Wait.printError("Plain: could not bring Plain forward: \(error.localizedDescription)") }
                    if let status { finish(status, message) }
                }
            }
        }

        /// Plain quitting, or stopping, ends the wait too: its tabs are gone.
        private func watch(_ pid: pid_t) {
            self.pid = pid
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
            source.setEventHandler { [self] in finish(0) }
            source.resume()
            exitWatch = source
            // Gone before the watch began: a watch on a process that is no more never fires.
            if kill(pid, 0) != 0, errno == ESRCH { finish(0) }
        }

        private func checkDone() {
            guard files.allSatisfy({ $0.tab.map(closedTabs.contains) == true }) else { return }
            if let front, front != pid {
                DistributedNotificationCenter.default().postNotificationName(
                    Wait.giveBack, object: nil, userInfo: ["pid": Int(front)], deliverImmediately: true)
            }
            finish(0)
        }

        func timeOut() {
            guard files.contains(where: { $0.tab == nil }) else { return }
            let missing = files.filter { $0.tab == nil }.map(\.name).joined(separator: ", ")
            finish(1, "Plain: no answer from Plain within \(Int(Wait.answerTime)) s for \(missing). Is it the same version as this command?")
        }

        func finish(_ status: Int32, _ message: String? = nil) {
            if let message { Wait.printError(message) }
            exit(status)
        }
    }
}
