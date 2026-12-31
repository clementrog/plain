import AppKit
import PlainKit

/// Send to Agent (⇧⌘D, and the Agent row of the ⌘K palette): saves, writes the handoff file,
/// and hands one line pointing at it to the session the file belongs to, on this Mac or on the other.
/// A closed conversation is resumed. Only when no session is known, or it cannot take the line, a
/// sheet offers to resume that conversation or start a new one, in a new Rex tab.
extension Document {
    /// The documents sending right now: a second press waits for the first to end.
    @MainActor private static var sending = Set<ObjectIdentifier>()
    /// Of those, the ones untitled at the press: saved since, maybe over a file an agent once wrote,
    /// but no agent wrote this text. They go to the sheet, never to an old writer of that path.
    @MainActor private static var untitled = Set<ObjectIdentifier>()

    /// What the checks put in place of the sheet: the choice it would get, or nil for Cancel.
    @MainActor static var sheetAnswer: ((_ reason: String, _ writer: WriterRecord?) -> HandoffChoice?)?
    /// What the checks read: each line Plain showed.
    @MainActor static var shown: [String] = []

    @objc func sendToAgent(_ sender: Any?) {
        // An untitled tab goes through the Save panel first: no agent wrote it, so the sheet follows.
        guard canSendToAgent, !Self.sending.contains(ObjectIdentifier(self)) else { return NSSound.beep() }
        guard conflicts.isEmpty else { return showHandoff("Conflicts are still open. Nothing sent.", .warning) }
        Self.sending.insert(ObjectIdentifier(self))
        if fileURL == nil { Self.untitled.insert(ObjectIdentifier(self)) }
        if isDocumentEdited {
            save(withDelegate: self, didSave: #selector(handoffSaved(_:didSave:contextInfo:)), contextInfo: nil)
        } else {
            handOff()
        }
    }

    /// A file, or an untitled tab with something in it to save. Not the Welcome tab.
    var canSendToAgent: Bool { !isWelcomeTab && (fileURL != nil || isDocumentEdited) }

    @objc private func handoffSaved(_ document: NSDocument, didSave: Bool, contextInfo: UnsafeMutableRawPointer?) {
        guard didSave, !isDocumentEdited else {
            finishHandoff()
            return showHandoff("Not saved, so nothing sent.", .quiet)
        }
        handOff()
    }

    /// After the save: on the store's queue, so what the save noted is there.
    private func handOff() {
        guard let url = fileURL else { return finishHandoff() }
        let path = seenPath ?? SeenStore.path(of: url)
        let anyWriter = !Self.untitled.contains(ObjectIdentifier(self))
        let text = content.snapshot()
        let yaml = content.isYAML
        let now = Date()
        let work = beginSend()
        // A copy of a file on the other Mac: the send runs there. See HandoffRemote.swift.
        let origin = anyWriter ? RemoteOrigin.of(path) : nil
        if let origin, origin.oneWay {
            showHandoff("This tab is a one-way copy from the \(origin.mac): your saves never reach it. Nothing sent.", .warning)
            return finishHandoff()
        }
        SeenStore.queue.async { [weak self] in
            let prepared = Self.prepare(path: path, text: text, yaml: yaml, date: now, anyWriter: anyWriter, remote: origin)
            // What was sent, for the bars beside it, before it can go.
            let sentRanges = Self.sentRanges(path: path, text: text, yaml: yaml)
            DispatchQueue.main.async { work.marks?.setRanges(sentRanges) }
            if case .remote(let handoff, let base, let sent) = prepared, let origin {
                DispatchQueue.global(qos: .userInitiated).async {
                    let reply = Remote.deliver(handoff, origin: origin, base: base)
                    DispatchQueue.main.async {
                        work.handoff = reply.line.flatMap(Handoff.handoffPath(inLine:))
                        self?.handle(reply.outcome, line: reply.line ?? "", writer: reply.writer, file: path, sent: sent,
                                     remote: (origin, reply.folder, base))
                        // A session of this Mac: the end of its turn is known here.
                        if reply.writer?.mac == nil { self?.waitThere(origin) }
                    }
                }
                return
            }
            guard case .ready(let line, let writer, let sent, let base) = prepared else {
                DispatchQueue.main.async {
                    if case .stop(let why) = prepared { self?.showHandoff(why, why.hasPrefix("Nothing") ? .quiet : .warning) }
                    self?.finishHandoff()
                }
                return
            }
            DispatchQueue.main.async { work.handoff = Handoff.handoffPath(inLine: line) }
            DispatchQueue.global(qos: .userInitiated).async {
                // No session of this Mac made the text: the one of the other Mac that did.
                if anyWriter, let away = Remote.deliverAway(line: line, path: path, base: base, chosen: writer) {
                    DispatchQueue.main.async {
                        // Not taken there: the sheet, whose new session works on this Mac, with its own handoff file.
                        if case .needsSession(let why) = away.outcome {
                            self?.handle(.needsSession("On the \(away.origin.mac): \(why)"), line: line, writer: nil, file: path, sent: sent)
                            return
                        }
                        work.handoff = away.handoff
                        self?.handle(away.outcome, line: line, writer: away.writer, file: path, sent: sent)
                        self?.waitThere(away.origin)
                    }
                    return
                }
                // One on the other Mac is never started here.
                let writer = writer?.mac == nil ? writer : nil
                let outcome = writer.map { Delivery.deliver(line, to: $0) }
                    ?? .needsSession("Plain does not know which session wrote this file.")
                DispatchQueue.main.async { self?.handle(outcome, line: line, writer: writer, file: path, sent: sent) }
            }
        }
    }

    enum Prepared {
        /// `sent`: what goes, for the pill: "3 changes · 2 notes".
        case ready(line: String, writer: WriterRecord?, sent: String, base: String?)
        /// For the other Mac's Plain: the handoff text, written as if there, not saved here, and the
        /// fingerprint of the version the user started editing from, to pick its writer there.
        case remote(handoff: String, base: String?, sent: String)
        case stop(String)
    }

    /// "3 changes · 2 notes", "1 change", "2 notes": each change a run of lines the diff adds or removes.
    static func sentSummary(changes: String, notes: Int) -> String {
        var runs = 0, inRun = false, inBody = false
        for line in changes.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("@@") { inBody = true; inRun = false; continue }
            let changed = inBody && (line.hasPrefix("+") || line.hasPrefix("-"))
            if changed && !inRun { runs += 1 }
            inRun = changed
        }
        var parts: [String] = []
        if runs > 0 { parts.append(runs == 1 ? "1 change" : "\(runs) changes") }
        if notes > 0 { parts.append(notes == 1 ? "1 note" : "\(notes) notes") }
        return parts.joined(separator: " · ")
    }

    /// The handoff file, written, and the line that points at it. Nothing to send when nothing was
    /// changed in Plain since the agent's last write and no note is open.
    /// The diff is taken from the text saved at the click, not from the file read again: an agent may
    /// write the file meanwhile.
    /// `opened`: the text is not in a tab (a send from the phone, `Plain --send`): the baseline is the one
    /// opening that text in a tab would give (`rememberOnOpen`), without writing the store.
    /// `to`: the agent beside a terminal pane, in place of the session that wrote the file.
    static func prepare(path: String, text: String, yaml: Bool, date: Date, anyWriter: Bool = true,
                        remote: RemoteOrigin? = nil, opened: Bool = false, to beside: WriterRecord? = nil) -> Prepared {
        let entry = opened ? PhoneSend.asOpened(SeenStore.read(path), path: path, text: text) : SeenStore.read(path)
        var changes = entry.map { Changes.diff(path, other: $0.other, saved: text) ?? Changes.same }
            ?? Changes.report(path, unsavedTabs: false).text
        let notes = Handoff.notes(in: text, yaml: yaml)
        if notes.isEmpty, entry == nil || changes == Changes.same {
            return .stop("Nothing to send: no change saved since the agent last wrote this file, and no note.")
        }
        guard Handoff.fitsInLine(path) else { return .stop("This file's path has a line break: Plain cannot type it.") }
        if let remote {
            // The agent there knows the file by its own path, in the diff's labels too.
            changes = changes.split(separator: "\n", omittingEmptySubsequences: false).enumerated().map { index, line in
                index < 2 && (line.hasPrefix("--- ") || line.hasPrefix("+++ ")) ? line.replacingOccurrences(of: path, with: remote.path) : String(line)
            }.joined(separator: "\n")
            let sent = sentSummary(changes: entry == nil || changes == Changes.same ? "" : changes, notes: notes.count)
            return .remote(handoff: Handoff.compose(path: remote.path, changes: changes, notes: notes, writer: nil, date: date),
                           base: entry?.other.map(Handoff.fingerprint), sent: sent)
        }
        let writer = beside ?? (anyWriter ? Writers.choose(Writers.candidates(of: path), other: entry?.other) : nil)
        let handoffText = Handoff.compose(path: path, changes: changes, notes: notes, writer: writer, date: date)
        guard let handoff = try? Handoff.save(handoffText, for: path, date: date), Handoff.fitsInLine(handoff) else {
            return .stop("Plain could not write the handoff file.")
        }
        let sent = sentSummary(changes: entry == nil || changes == Changes.same ? "" : changes, notes: notes.count)
        return .ready(line: Handoff.line(file: path, handoff: handoff), writer: writer, sent: sent, base: entry?.other.map(Handoff.fingerprint))
    }

    private func handle(_ outcome: Delivery.Outcome, line: String, writer: WriterRecord?, file: String, sent: String,
                        remote: (origin: RemoteOrigin, folder: String?, base: String?)? = nil) {
        switch outcome {
        case .sent(let words):
            showSent(words, agent: writer?.agent == "codex" ? "codex" : "claude", detail: sent)
            finishHandoff()
        case .held(let words):
            showHandoff(words, .warning)
            finishHandoff()
        case .needsSession(let reason):
            askForSession(reason, line: line, writer: writer, file: file, sent: sent, remote: remote)
        }
    }

    /// A send that went on the other Mac: the end of its turn is known there, waited on over ssh.
    private func waitThere(_ origin: RemoteOrigin) {
        guard let work = agentWork, work.state == .working, let handoff = work.handoff, !RemoteTurn.isWaiting(handoff) else { return }
        RemoteTurn.start(for: self, handoff: handoff, origin: origin)
    }

    private func finishHandoff() {
        Self.sending.remove(ObjectIdentifier(self))
        Self.untitled.remove(ObjectIdentifier(self))
    }

    // MARK: The sheet

    private func askForSession(_ reason: String, line: String, writer: WriterRecord?, file: String, sent: String,
                               remote: (origin: RemoteOrigin, folder: String?, base: String?)? = nil) {
        if remote == nil && Rex.executable() == nil {
            showHandoff("Rex is not installed. Nothing sent. The handoff file is kept.", .warning)
            finishHandoff()
            return
        }
        let fallback = remote.map { $0.folder ?? ($0.origin.path as NSString).deletingLastPathComponent } ?? Self.projectFolder(of: file)
        let open: (HandoffChoice?) -> Void = { [weak self] choice in
            guard let choice else {
                self?.showHandoff("Nothing sent. The handoff file is kept.", .quiet)
                self?.finishHandoff()
                return
            }
            if let origin = remote?.origin {
                // On the Mac that owns the file, never here: the agent works on the real file.
                DispatchQueue.global(qos: .userInitiated).async {
                    let agent = choice.kind == .newCodex || (choice.kind == .resume && writer?.agent == "codex") ? "codex" : "claude"
                    let (opened, words) = Remote.openSession(choice.kind, folder: choice.folder, line: line, origin: origin,
                                                             base: remote?.base)
                    DispatchQueue.main.async {
                        if opened { self?.showSent(words, agent: agent, detail: sent) } else { self?.showHandoff(words, .warning) }
                        self?.waitThere(origin)
                        self?.finishHandoff()
                    }
                }
                return
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let agent = choice.kind == .newCodex || (choice.kind == .resume && writer?.agent == "codex") ? "codex" : "claude"
                let opened = choice.open(writer: writer, line: line, path: file)
                DispatchQueue.main.async {
                    if let opened {
                        self?.showSent(opened, agent: agent, detail: sent)
                    } else {
                        self?.showHandoff("Rex did not open the tab. Nothing sent.", .warning)
                    }
                    self?.finishHandoff()
                }
            }
        }
        if let answer = Self.sheetAnswer {
            return open(answer(reason, writer))
        }
        HandoffSheet.ask(reason: reason, writer: writer, folder: writer?.cwd ?? fallback, on: remote?.origin.mac,
                         window: windowForSheet, answer: open)
    }

    /// The folder a new session starts in when no session wrote the file: the repository holding it,
    /// else its own folder.
    static func projectFolder(of file: String) -> String {
        var folder = (file as NSString).deletingLastPathComponent
        let start = folder
        while folder != "/" && !folder.isEmpty {
            if FileManager.default.fileExists(atPath: (folder as NSString).appendingPathComponent(".git")) { return folder }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return start
    }

    // MARK: What Plain shows

    /// Why nothing went, or not all of it: the words, in the pill at the bottom of the window.
    func showHandoff(_ words: String, _ tone: HandoffTone) {
        Self.shown.append(words)
        sendDropped()
        guard !Checks.running || editorController?.window?.isVisible == true else { return }
        HandoffToast.show(words, tone: tone, in: editorController?.window)
    }

    /// It went: no pill. The page plays the wave (SentWave.swift); the words, and what went, go to
    /// VoiceOver. A pill still showing from a failure before goes.
    func showSent(_ words: String, agent: String, detail: String) {
        Self.shown.append(words)
        sendWent(agent: agent)
        guard !Checks.running || editorController?.window?.isVisible == true else { return }
        HandoffToast.current?.leave()
        guard let window = editorController?.window else { return }
        if let editor = editorController?.editor { SentWave.play(over: editor, agent: agent) }
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: [words, detail].filter { !$0.isEmpty }.joined(separator: ", "),
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

/// What the sheet chose.
struct HandoffChoice: Equatable {
    enum Kind: Equatable { case resume, newClaude, newCodex }
    var kind: Kind
    var folder: String

    /// Opens the tab, and notes that the file belongs to the session in it, so that the next send goes
    /// there with no question. A new Codex picks its own id: its first write says it.
    func open(writer: WriterRecord?, line: String, path: String) -> String? {
        let id = UUID().uuidString.lowercased()
        let label = kind == .newCodex || (kind == .resume && writer?.agent == "codex") ? "codex" : "claude"
        guard let opened = Rex.openTab(Self.command(kind, writer: writer, line: line, newID: id), label: label,
                                       folder: folder, writer: writer) else { return nil }
        switch kind {
        case .resume:
            if var writer { writer.path = path; Links.sent(writer, opened: true) }
        case .newClaude:
            Links.sent(WriterRecord(path: path, agent: "claude", session: id, cwd: folder, time: 0), opened: true)
        case .newCodex: break
        }
        return opened
    }

    /// What the new tab runs, the line as its first prompt. Resume uses the writer's account or config directory.
    static func command(_ kind: Kind, writer: WriterRecord?, line: String, newID: String? = nil) -> [String] {
        switch kind {
        case .resume:
            let codex = writer?.agent == "codex"
            let usesAccounts = Accounts.usesScript()
            return Command(tool: codex ? "codex" : "claude", arguments: [codex ? "resume" : "--resume", writer?.session ?? "", line],
                           account: usesAccounts ? writer.flatMap { Accounts.label(of: $0) } : nil,
                           agentHome: usesAccounts ? nil : writer?.home).line
        case .newClaude: return Command(tool: "claude", arguments: (newID.map { ["--session-id", $0] } ?? []) + [line]).line
        case .newCodex: return Command(tool: "codex", arguments: [line]).line
        }
    }
}

/// The sheet: resume that conversation, a new Claude, a new Codex, and the folder.
@MainActor enum HandoffSheet {
    /// `mac`: the other Mac the file lives on, where the session opens; its folders are not this Mac's
    /// to browse, so Choose… is left out.
    static func ask(reason: String, writer: WriterRecord?, folder: String, on mac: String? = nil, window: NSWindow?,
                    answer: @escaping (HandoffChoice?) -> Void) {
        let alert = NSAlert()
        alert.messageText = mac.map { "On the \($0): " + reason } ?? reason
        alert.informativeText = "Plain can open a session in a new Rex tab\(mac.map { " on the \($0)" } ?? ""), "
            + "with your changes and notes as its first message."
        var radios: [(NSButton, HandoffChoice.Kind)] = []
        func radio(_ title: String, _ kind: HandoffChoice.Kind) {
            let button = NSButton(radioButtonWithTitle: title, target: nil, action: nil)
            button.target = RadioGroup.shared
            button.action = #selector(RadioGroup.picked(_:))
            radios.append((button, kind))
        }
        // With account routing active, Resume needs an account Plain can name.
        if let writer, !Accounts.usesScript() || Accounts.label(of: writer) != nil {
            let short = String(writer.session.prefix(8))
            radio("Resume that \(writer.agentName) conversation (\(short)…)", .resume)
        }
        radio("New Claude", .newClaude)
        radio("New Codex", .newCodex)
        radios[0].0.state = .on
        RadioGroup.shared.buttons = radios.map(\.0)

        let label = NSTextField(labelWithString: "Folder:")
        let folders = FolderPicker(folder: folder, canChoose: mac == nil)
        let row = NSStackView(views: [label, folders.popup])
        row.spacing = 8
        let stack = NSStackView(views: radios.map(\.0) + [row])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(14, after: radios.last!.0)
        stack.frame = NSRect(x: 0, y: 0, width: 360, height: stack.fittingSize.height)
        folders.popup.widthAnchor.constraint(lessThanOrEqualToConstant: 300).isActive = true
        alert.accessoryView = stack
        alert.addButton(withTitle: "Open")
        alert.addButton(withTitle: "Cancel")
        let handle: (NSApplication.ModalResponse) -> Void = { response in
            withExtendedLifetime(folders) {}
            guard response == .alertFirstButtonReturn,
                  let kind = radios.first(where: { $0.0.state == .on })?.1 else { return answer(nil) }
            answer(HandoffChoice(kind: kind, folder: folders.folder))
        }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: handle)
        } else {
            handle(alert.runModal())
        }
    }

    /// Radio buttons in one group: each is its own target otherwise.
    final class RadioGroup: NSObject {
        static let shared = RadioGroup()
        var buttons: [NSButton] = []
        @objc func picked(_ sender: NSButton) {
            for button in buttons { button.state = button === sender ? .on : .off }
        }
    }

    /// The folder, and Choose… to pick another.
    final class FolderPicker: NSObject {
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        private(set) var folder: String
        private let canChoose: Bool

        init(folder: String, canChoose: Bool = true) {
            self.folder = folder
            self.canChoose = canChoose
            super.init()
            popup.target = self
            popup.action = #selector(changed(_:))
            fill()
        }

        private func fill() {
            popup.removeAllItems()
            popup.addItem(withTitle: (folder as NSString).abbreviatingWithTildeInPath)
            popup.lastItem?.toolTip = folder
            if canChoose {
                popup.menu?.addItem(.separator())
                popup.addItem(withTitle: "Choose…")
            }
            popup.selectItem(at: 0)
        }

        @objc private func changed(_ sender: NSPopUpButton) {
            guard canChoose, sender.indexOfSelectedItem == sender.numberOfItems - 1 else { return }
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.directoryURL = URL(fileURLWithPath: folder)
            panel.prompt = "Choose"
            if panel.runModal() == .OK, let url = panel.url { folder = url.path }
            fill()
        }
    }
}
