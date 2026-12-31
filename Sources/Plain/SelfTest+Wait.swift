import AppKit
import PlainKit

/// `Plain --wait`, the real command run as a terminal tool runs it: it opens the files in this Plain,
/// waits until their tabs close, and comes back with exit 0. Then git with it as its editor.
extension SelfTest {
    /// The command, started as `$EDITOR` would be. Its messages go to `errors`.
    final class Waiting {
        let process = Process()
        let errors = Pipe()
        var message: String { String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "" }
        var ended0: Bool { !process.isRunning && process.terminationReason == .exit && process.terminationStatus == 0 }
    }

    func startWait(_ paths: [String], executable: URL? = nil) -> Waiting {
        let waiting = Waiting()
        waiting.process.executableURL = executable ?? Bundle.main.executableURL
        waiting.process.arguments = ["--wait"] + paths
        waiting.process.standardOutput = FileHandle.nullDevice
        waiting.process.standardError = waiting.errors
        try? waiting.process.run()
        return waiting
    }

    private func shown(_ url: URL, _ timeout: Double = 6) async -> Document? {
        await until(timeout) { self.document(at: url)?.editorController?.window?.isVisible == true }
        return document(at: url)
    }

    private func status(_ waiting: Waiting) -> String {
        waiting.process.isRunning ? "still running"
            : "reason \(waiting.process.terminationReason.rawValue) status \(waiting.process.terminationStatus)"
    }

    func testWait() async {
        guard Bundle.main.bundlePath.hasSuffix(".app"), let executable = Bundle.main.executableURL else {
            check("wait: runs from the app bundle", false, Bundle.main.bundlePath)
            return
        }

        // A Markdown file, Plain running.
        let plan = write("wait/plan.md", "plan\n")
        let first = startWait([plan.path])
        guard let planDocument = await shown(plan), let planWindow = window(planDocument) else {
            check("wait: the file opens", false, status(first))
            first.process.terminate()
            return
        }
        await drain()
        check("wait: the file opens in a tab of the window, selected, with Plain in front",
              frontTab(planWindow) === planWindow && NSApp.isActive && NSApp.keyWindow === planWindow && !planDocument.content.isYAML)
        await pause(0.5)
        check("wait: the command waits while the tab is open", first.process.isRunning)
        textView(planDocument).setSelectedRange(NSRange(location: 0, length: 0))
        await type("Done ")
        await press("s", [.command])
        await until(2) { !planDocument.isDocumentEdited }
        await pause(0.5)
        check("wait: a save does not end the wait", first.process.isRunning && text(plan) == "Done plan\n")
        await press("w", [.command])
        await until(5) { !first.process.isRunning }
        check("wait: ⌘W ends it, exit 0, the bytes on disk as typed", first.ended0 && text(plan) == "Done plan\n",
              "\(status(first)) text \(text(plan)?.debugDescription ?? "nil")")
        if first.process.isRunning { first.process.terminate() }

        // A file already open: no second tab, it waits on that one.
        let openFile = write("wait/open.md", "open\n")
        guard let already = await open(openFile) else {
            check("wait: opens a file to be already open", false)
            return
        }
        let count = documents.count
        let second = startWait([openFile.path])
        await pause(1.5)
        check("wait: a file already open gets no second tab, and the command waits on its tab",
              second.process.isRunning && documents.count == count && document(at: openFile) === already,
              "documents \(documents.count) of \(count), \(status(second))")
        window(already)?.makeKeyAndOrderFront(nil)
        await drain()
        await press("w", [.command])
        await until(5) { !second.process.isRunning }
        check("wait: closing that tab ends it with exit 0", second.ended0, status(second))

        // Two files, one with spaces in its path, one that does not exist yet.
        let spaced = write("wait/two files/first one.md", "first\n")
        let missing = folder.appendingPathComponent("wait/two files/new one.md")
        let before = documents.count
        let third = startWait([spaced.path, missing.path])
        let one = await shown(spaced), two = await shown(missing)
        check("wait: two files open in two tabs, a path with spaces too", one != nil && two != nil && documents.count == before + 2,
              "\(documents.count) documents, \(before) before, \(status(third))")
        check("wait: a file that does not exist is made empty first", bytes(missing) == [])
        if let one, let oneWindow = window(one) {
            oneWindow.makeKeyAndOrderFront(nil)
            await drain()
            await press("w", [.command])
        }
        await pause(0.8)
        check("wait: with one of its two tabs closed, it still waits", third.process.isRunning && document(at: spaced) == nil,
              status(third))
        if let two, let twoWindow = window(two) {
            twoWindow.makeKeyAndOrderFront(nil)
            await drain()
            await press("w", [.command])
        }
        await until(5) { !third.process.isRunning }
        check("wait: once both are closed it ends, exit 0", third.ended0, status(third))

        // Ctrl-C in the terminal.
        let kept = write("wait/kept.md", "kept\n")
        let fourth = startWait([kept.path])
        let keptDocument = await shown(kept)
        fourth.process.interrupt()
        await until(3) { !fourth.process.isRunning }
        await pause(0.5)
        check("wait: Ctrl-C stops the command and leaves the tab as it is",
              !fourth.process.isRunning && fourth.process.terminationReason == .uncaughtSignal
                && keptDocument != nil && document(at: kept) === keptDocument && window(keptDocument!)?.isVisible == true,
              status(fourth))
        await closeAll()

        // A file that is not UTF-8: the app refuses it, and the command prints an error and fails. AppKit shows the
        // message inside the open LaunchServices sent, in a modal loop where the steps of this test wait:
        // what was shown is read, and Return pressed, from that loop, once the command has ended.
        let latin = write("wait/latin1.md", Array("caf".utf8) + [0xE9, 0x0A])
        let fifth = startWait([latin.path])
        let process = fifth.process
        final class Seen: @unchecked Sendable { var alert = "" }
        let seen = Seen()
        Thread.detachNewThread {
            let deadline = Date().addingTimeInterval(15)
            while process.isRunning && Date() < deadline { usleep(50_000) }
            usleep(800_000)
            CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
                MainActor.assumeIsolated {
                    guard let modal = NSApp.modalWindow else { return }
                    seen.alert = self.labels(in: modal)
                    self.post(characters: "\r", code: 36, [])
                }
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
        await until(20) { !process.isRunning && !seen.alert.isEmpty && NSApp.modalWindow == nil }
        await pause(0.3)
        let refusal = process.isRunning ? "" : fifth.message
        check("wait: a file that is not UTF-8 is refused with the message, and the command exits non-zero with it",
              seen.alert.contains("UTF-8") && NSApp.modalWindow == nil && !process.isRunning && process.terminationStatus != 0
                && refusal.contains("UTF-8") && document(at: latin) == nil,
              "alert \(seen.alert.debugDescription) \(status(fifth)) message \(refusal.debugDescription)")
        if process.isRunning { process.terminate() }

        await testWaitFromAnotherApp()
        await testWaitWithGit(executable)
        await testWaitOtherBundle()
    }

    /// From another app in front, as from a terminal: Plain comes to the front, then gives it back.
    private func testWaitFromAnotherApp() async {
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else {
            check("wait: Finder runs, to stand for the terminal", false)
            return
        }
        NSApp.yieldActivation(to: finder)
        finder.activate()
        let away = await until(3) { NSWorkspace.shared.frontmostApplication?.processIdentifier == finder.processIdentifier }
        let back = write("wait/back.md", "back\n")
        let waiting = startWait([back.path])
        let backDocument = await shown(back)
        let front = await until(4) { NSApp.isActive && backDocument.flatMap { self.window($0) }?.isKeyWindow == true }
        check("wait: with another app in front, the file opens with Plain in front", away && front,
              "away \(away) front \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "nil")")
        guard front else {
            waiting.process.terminate()
            await regainFront()
            return
        }
        await regainFront()
        await press("w", [.command])
        await until(5) { !waiting.process.isRunning }
        let returned = await until(4) { NSWorkspace.shared.frontmostApplication?.processIdentifier == finder.processIdentifier }
        check("wait: when it returns, the app that was in front comes back to the front", waiting.ended0 && returned,
              "\(status(waiting)) front \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "nil")")
        await regainFront()
    }

    /// A real `git commit` with `GIT_EDITOR` set to the command: the message typed in Plain is the commit's.
    private func testWaitWithGit(_ executable: URL) async {
        let repo = folder.appendingPathComponent("wait/repo")
        try? FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        write("wait/repo/a.txt", "a\n")
        // Nothing of this Mac's git settings: no hooks, no signing, no template.
        let environment = ["HOME": repo.path, "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
                           "GIT_EDITOR": "'\(executable.path)' --wait", "LANG": "en_US.UTF-8"]
        func git(_ arguments: [String]) -> Process {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-c", "user.name=Self Test", "-c", "user.email=selftest@example.invalid"] + arguments
            process.currentDirectoryURL = repo
            process.environment = environment
            process.standardOutput = Pipe()
            process.standardError = Pipe()
            return process
        }
        func runNow(_ arguments: [String]) -> (Int32, String) {
            let process = git(arguments)
            guard (try? process.run()) != nil else { return (-1, "") }
            let out = (process.standardOutput as! Pipe).fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(data: out, encoding: .utf8) ?? "")
        }
        guard runNow(["init", "-q"]).0 == 0, runNow(["add", "a.txt"]).0 == 0 else {
            check("wait: git runs here", false, "git init or add failed")
            return
        }
        let commit = git(["commit"])
        try? commit.run()
        let message = repo.appendingPathComponent(".git/COMMIT_EDITMSG")
        guard let editMessage = await shown(message, 10) else {
            check("wait: git commit opens COMMIT_EDITMSG in Plain", false, "git running \(commit.isRunning)")
            commit.terminate()
            return
        }
        await drain()
        let lines = drawn(editMessage)
        check("wait: COMMIT_EDITMSG is shown as typed: git's # lines are no headings",
              editMessage.content.isYAML && editMessage.content.string.contains("\n# ") && lines.count >= 3
                && lines.allSatisfy { $0.hiddenCount == 0 && $0.runs.allSatisfy { $0.style == "plain" } },
              lines.map(\.description).joined(separator: "\n"))
        textView(editMessage).setSelectedRange(NSRange(location: 0, length: 0))
        await type("Fix the thing")
        await press("s", [.command])
        await until(2) { !editMessage.isDocumentEdited }
        await pause(0.5)
        check("wait: git still waits after the save", commit.isRunning)
        await press("w", [.command])
        await until(10) { !commit.isRunning }
        let logged = runNow(["log", "-1", "--format=%B"])
        check("wait: git commit ends with the message typed in Plain",
              !commit.isRunning && commit.terminationStatus == 0
                && logged.1.trimmingCharacters(in: .whitespacesAndNewlines) == "Fix the thing",
              "git \(commit.isRunning ? "running" : "status \(commit.terminationStatus)") log \(logged.1.debugDescription) "
                + "says \((commit.isRunning ? "" : String(data: (commit.standardError as! Pipe).fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "").debugDescription) "
                + "file \(text(message)?.debugDescription ?? "nil") .git holds \(listing(repo.appendingPathComponent(".git"))) tab at \(editMessage.fileURL?.path ?? "nil")")
        if commit.isRunning { commit.terminate() }

        // A message typed and left, then closed without a save, calls the commit off: this tab is never
        // saved by itself.
        write("wait/repo/a.txt", "b\n")
        guard runNow(["add", "a.txt"]).0 == 0 else { return check("wait: git add runs again", false) }
        let calledOff = git(["commit"])
        try? calledOff.run()
        guard let dropped = await shown(message, 10), let droppedWindow = window(dropped) else {
            check("wait: a second git commit opens COMMIT_EDITMSG in Plain", false, "git running \(calledOff.isRunning)")
            calledOff.terminate()
            return
        }
        await drain()
        let template = text(message)
        textView(dropped).setSelectedRange(NSRange(location: 0, length: 0))
        await type("Not this")
        _ = await open(write("wait/elsewhere.md", "elsewhere\n"))
        let untouched = text(message) == template && dropped.isDocumentEdited
        droppedWindow.makeKeyAndOrderFront(nil)
        await drain()
        await press("w", [.command])
        let question = await sheet(on: dropped)
        check("wait: leaving a commit message does not save it, and ⌘W asks", untouched && question != nil,
              "untouched \(untouched) asked \(question != nil)")
        if let question { await dontSave(question) }
        await until(10) { !calledOff.isRunning }
        check("wait: closed without a save, git calls the commit off",
              !calledOff.isRunning && calledOff.terminationStatus != 0 && runNow(["log", "--format=%s"]).1 == "Fix the thing\n",
              calledOff.isRunning ? "git still running" : "git status \(calledOff.terminationStatus)")
        if calledOff.isRunning { calledOff.terminate() }
    }

    /// Another build of Plain, by its bundle id (Plain Dev and Plain differ only there): its command
    /// starts it when it is not running, once, and neither build answers the other's command.
    private func testWaitOtherBundle() async {
        let id = "com.clementrog.plain.waittest"
        let copy = folder.appendingPathComponent("wait/Other Plain.app")
        let plist = copy.appendingPathComponent("Contents/Info.plist")
        do {
            try FileManager.default.copyItem(at: Bundle.main.bundleURL, to: copy)
            var info = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as! [String: Any]
            info["CFBundleIdentifier"] = id
            info["CFBundleName"] = "Plain Wait Test"
            info["CFBundleDisplayName"] = "Plain Wait Test"
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: plist)
        } catch {
            check("wait: a copy of Plain under another bundle id", false, "\(error)")
            return
        }
        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["--force", "--sign", "-", copy.path]
        sign.standardError = FileHandle.nullDevice
        try? sign.run()
        sign.waitUntilExit()
        defer {
            let unregister = Process()
            unregister.executableURL = URL(fileURLWithPath: "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister")
            unregister.arguments = ["-u", copy.path]
            try? unregister.run()
            unregister.waitUntilExit()
            try? FileManager.default.removeItem(at: copy)
            if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
                try? FileManager.default.removeItem(at: support.appendingPathComponent(id))
            }
        }
        var answers = 0
        let observer = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(id + ".wait.opened"), object: nil, queue: .main) { note in
            if note.userInfo?["tab"] != nil { MainActor.assumeIsolated { answers += 1 } }
        }
        defer { DistributedNotificationCenter.default().removeObserver(observer) }

        let theirs = write("wait/theirs.md", "theirs\n")
        let other = startWait([theirs.path], executable: copy.appendingPathComponent("Contents/MacOS/Plain"))
        func copies() -> [NSRunningApplication] {
            NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { $0.processIdentifier != other.process.processIdentifier }
        }
        let answered = await until(20) { answers == 1 }
        await pause(1.5)
        let started = copies()
        check("wait: with that Plain not running, its command starts it, once, and the file opens there, not here",
              sign.terminationStatus == 0 && answered && started.count == 1 && document(at: theirs) == nil && other.process.isRunning,
              "signed \(sign.terminationStatus) answered \(answers) copies \(started.count) here \(document(at: theirs) != nil) \(status(other))")
        await regainFront()

        // This build's command, with the other one running: the file opens here.
        let mine = write("wait/mine.md", "mine\n")
        let waiting = startWait([mine.path])
        let mineDocument = await shown(mine)
        await drain()
        check("wait: with another build running, this build's command opens its file here",
              mineDocument != nil && copies().count == 1 && answers == 1, "copies \(copies().count) answers \(answers)")
        if mineDocument != nil { await press("w", [.command]) }
        await until(5) { !waiting.process.isRunning }
        check("wait: closing it ends this command and not the other one", waiting.ended0 && other.process.isRunning,
              "\(status(waiting)), other \(status(other))")

        // The other Plain quits: its command ends, exit 0.
        started.forEach { $0.terminate() }
        if !(await until(10) { !other.process.isRunning }) { started.forEach { $0.forceTerminate() } }
        await until(5) { !other.process.isRunning }
        check("wait: that Plain quitting ends its command, exit 0", other.ended0, status(other))
        if other.process.isRunning { other.process.terminate() }
        await regainFront()
    }
}
