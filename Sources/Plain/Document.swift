import AppKit
import PlainKit

/// One Markdown file. A file on disk changes when the user saves it, or leaves its tab
/// (`saveOnLeaving`): never while they type, and there are no versions.
final class Document: NSDocument {
    let content = TextContent()

    /// The bytes of the file as Plain last loaded or saved them. nil while there is no file yet.
    /// A save never replaces bytes on disk that differ from these without asking.
    private(set) var diskVersion: Data? {
        didSet { notMerged = false }
    }
    /// The file changed on disk while the tab had unsaved edits, and could not be merged at all: it
    /// added or removed the byte order mark, or is not UTF-8. The bar under the tabs says so; the
    /// next save asks which version wins.
    private(set) var notMerged = false {
        didSet { if notMerged != oldValue { editorController?.showChanges() } }
    }
    private var writtenBytes: Data?
    /// The path what Plain remembers of this file is kept under. See Document+Seen.swift.
    var seenPath: String?
    /// Who wrote the version Plain last read from someone else: "claude", "codex", or nil. See Document+Seen.swift.
    var writerAgent: String?
    /// A send under way, from the click of ⇧⌘D until it went or did not. See AgentWork.swift.
    var pendingWork: AgentWork? {
        didSet { if pendingWork !== oldValue { TurnWatch.update() } }
    }
    /// The send that went, while its agent is still on it: the tab shows it working. See AgentWork.swift.
    var agentWork: AgentWork? {
        didSet {
            guard agentWork !== oldValue else { return }
            // A wait on the other Mac for the one before stops with it, and its bars go.
            if let handoff = oldValue?.handoff { RemoteTurn.stop(handoff) }
            oldValue?.marks?.remove()
            editorController?.showChanges()
            TurnWatch.update()
        }
    }

    override class var autosavesInPlace: Bool { false }

    /// Set in a terminal pane, where nobody could see an alert or answer it: what an alert would ask
    /// goes here with its buttons, the first one Cancel, and what an error would say. See PaneSession.swift.
    var pane: (ask: (String, [String], @escaping (NSApplication.ModalResponse) -> Void) -> Void, tell: (String) -> Void)?

    @discardableResult override func presentError(_ error: Error) -> Bool {
        guard let pane else { return super.presentError(error) }
        pane.tell(error.localizedDescription)
        return false
    }
    override class var autosavesDrafts: Bool { false }
    override class var preservesVersions: Bool { false }
    override class var usesUbiquitousStorage: Bool { false }
    override class func canConcurrentlyReadDocuments(ofType typeName: String) -> Bool { false }
    override func canAsynchronouslyWrite(to url: URL, ofType typeName: String,
                                         for saveOperation: NSDocument.SaveOperationType) -> Bool { false }

    var editorController: EditorWindowController? { windowControllers.first as? EditorWindowController }

    fileprivate func finishNoteDraft() {
        editorController?.textView.closeNoteEditor()
    }

    override func makeWindowControllers() {
        let controller = EditorWindowController(content: content)
        addWindowController(controller)
        controller.joinTabs()
        rememberOnOpen()
    }

    /// Names this tab to a `Plain --wait` on its file. See Wait.swift.
    let waitToken = UUID().uuidString

    /// A `Plain --wait` waits on this tab. See Wait.swift.
    var isWaitedOn = false

    override func shouldCloseWindowController(_ windowController: NSWindowController, delegate: Any?,
                                              shouldClose shouldCloseSelector: Selector?,
                                              contextInfo: UnsafeMutableRawPointer?) {
        finishNoteDraft()
        super.shouldCloseWindowController(windowController, delegate: delegate, shouldClose: shouldCloseSelector,
                                          contextInfo: contextInfo)
    }

    override func close() {
        pendingWork = nil
        agentWork = nil
        noteSeenOnDisk()
        super.close()
        Wait.noteClosed(self)
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(markAsSeen(_:)) { return editorController?.editor.baseline != nil }
        if item.action == #selector(NSDocument.rename(_:)) { return editorController?.window != nil }
        if item.action == #selector(sendToAgent(_:)) { return canSendToAgent }
        return super.validateUserInterfaceItem(item)
    }

    override func updateChangeCount(_ change: NSDocument.ChangeType) {
        // Keep on one change, its undo and its redo change what was seen, never the text: the
        // tab does not count as edited for them.
        let keep = ChangeMarks.keepUndoName
        if change == .changeDone || change == .changeRedone, undoManager?.undoActionName == keep { return }
        if change == .changeUndone, undoManager?.redoActionName == keep { return }
        let was = isDocumentEdited
        super.updateChangeCount(change)
        noteEditedState(was: was)
    }

    // MARK: Files that change on disk

    /// How long the file must stay quiet before it is read again. A writer that truncates and
    /// then writes would otherwise be read half done.
    static var settleTime: TimeInterval = 0.1
    private static let readQueue = DispatchQueue(label: "plain.reload", qos: .userInitiated)

    private var watcher: FileWatcher?
    /// The state of the text when the pending reload began. nil: no reload is pending.
    private var reloadBeganAt: Int?
    /// Counts what the disk reports. A read that was started for an earlier report is out of date.
    private var diskReports = 0
    private var settle: DispatchWorkItem?
    private var readsUnderWay = 0

    var isReloadPending: Bool { reloadBeganAt != nil || readsUnderWay > 0 }

    /// Stands in for a slow disk: called off the main thread once a file was read, before
    /// what was read is handed over. Set by the checks only.
    static var afterRead: ((URL) -> Void)?

    override var fileURL: URL? {
        didSet {
            guard fileURL != oldValue || watcher == nil else { return }
            watcher = fileURL.map { url in
                FileWatcher(path: FileCodec.resolve(url).path) { [weak self] in self?.fileMayHaveChanged() }
            }
        }
    }

    /// The file was written, replaced, deleted or put back. A reload begins here: it will replace
    /// the text only if nothing was typed from now until it is ready.
    func fileMayHaveChanged() {
        guard fileURL != nil else { return }
        diskReports += 1
        if reloadBeganAt == nil { reloadBeganAt = content.generation }
        settle?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.reloadIfUntouched() }
        settle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleTime, execute: work)
    }

    /// The file was moved or renamed, in Terminal, by an agent or in Finder: the tab follows it, by
    /// its identity, so a later reload or save is at the new place and nothing is written at the
    /// old one. With or without unsaved edits: the text is not touched. Not into the Trash, which
    /// is a delete, and not into the folder where Plain's own save puts the old version.
    /// Finder's moves come here too: with no autosave, NSDocument is no file presenter and is not
    /// told of them.
    func followIfMoved() {
        guard let watcher else { return }
        defer { watcher.forgetMove() }
        guard let url = fileURL, let found = watcher.whereIsTheFile() else { return }
        let path = FileCodec.resolve(url).path
        var st = stat()
        // Still at its place: nothing moved. Unless only the case of its name changed.
        if stat(path, &st) == 0, st.st_dev == found.device, st.st_ino == found.inode,
           found.path == path || found.path.lowercased() != path.lowercased() { return }
        guard found.path != path, !Self.isTrash(found.path), !found.path.contains(".kept-by-plain-") else { return }
        fileURL = URL(fileURLWithPath: found.path)
        noteMoved(to: URL(fileURLWithPath: found.path))
        hasMoved = true
        adoptFileDate()
        for controller in windowControllers { controller.synchronizeWindowTitleWithDocumentName() }
    }

    /// Followed to a new place since the last save. NSDocument, which does not know of the move,
    /// would ask about it on the next save. Plain's own question, on the bytes, is enough.
    private var hasMoved = false

    // MARK: Renaming

    /// File > Rename… or a double-click on the tab's title: renames the file on disk, in its folder.
    /// The file's bytes and the tab's text, saved or not, stay as they are; the tab and what Plain
    /// remembers of the file go to the new name, as for a move it followed. An existing name is
    /// refused and nothing changes. Returns the new place, nil when the name is the same.
    @discardableResult
    func renameFile(to typed: String) throws -> URL? {
        followIfMoved()
        guard let url = fileURL else { return nil }
        let old = FileCodec.resolve(url)
        let new = try Self.renamed(old, to: typed)
        guard new.path != old.path else { return nil }
        // Never over another file: the system refuses at the moment of the rename. A name that
        // differs only by case is the same file on a disk that ignores case, and is renamed.
        var here = stat(), there = stat()
        let sameFile = stat(old.path, &here) == 0 && lstat(new.path, &there) == 0
            && here.st_dev == there.st_dev && here.st_ino == there.st_ino
        let done = sameFile ? Darwin.rename(old.path, new.path) : renamex_np(old.path, new.path, UInt32(RENAME_EXCL))
        guard done == 0 else {
            if errno == EEXIST { throw RenameError.taken(new.lastPathComponent) }
            throw RenameError.failed(String(cString: strerror(errno)))
        }
        fileURL = new
        noteMoved(to: new)
        hasMoved = true
        adoptFileDate()
        // Another kind of name, another kind of file: `.md` to `.yml` shows it as typed.
        let type = DocumentController.type(of: new)
        if type != fileType {
            fileType = type
            editorController?.editor.mode = type == DocumentController.yamlType ? .yaml : .markdown
        }
        for controller in windowControllers { controller.synchronizeWindowTitleWithDocumentName() }
        return new
    }

    /// The extensions a typed name may change the kind with. Any other is part of the name.
    static let knownExtensions = ["md", "markdown", "yml", "yaml", "txt"]

    /// Where a file goes renamed to what was typed: in its folder. A name typed without an extension
    /// keeps the file's own one; with a known extension, or the file's own, it is taken as typed.
    static func renamed(_ url: URL, to typed: String) throws -> URL {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != ".", name != ".." else { throw RenameError.empty }
        guard !name.contains("/"), !name.contains(":") else { throw RenameError.slash }
        let own = url.pathExtension
        let typedExtension = (name as NSString).pathExtension.lowercased()
        let keepsTyped = !typedExtension.isEmpty && (knownExtensions + [own.lowercased()]).contains(typedExtension)
        let full = keepsTyped || own.isEmpty ? name : name + "." + own
        return url.deletingLastPathComponent().appendingPathComponent(full)
    }

    enum RenameError: LocalizedError, Equatable {
        case empty, slash
        case taken(String)
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .empty: return "Type a name."
            case .slash: return "A name can’t hold “/” or “:”."
            case .taken(let name): return "“\(name)” already exists in this folder. Choose another name."
            case .failed(let reason): return "The file could not be renamed: \(reason)."
            }
        }
    }

    static func isTrash(_ path: String) -> Bool {
        path.split(separator: "/").contains { $0 == ".Trash" || $0 == ".Trashes" }
    }

    private func reloadIfUntouched() {
        followIfMoved()
        guard let began = reloadBeganAt, let url = fileURL else { return }
        // Unsaved edits: what changed on disk is merged into them, when it can be.
        if isDocumentEdited {
            reloadBeganAt = nil
            return mergeFromDisk(url)
        }
        // A key since the reload began, undone since: the text stays.
        guard content.generation == began else {
            reloadBeganAt = nil
            return
        }
        let report = diskReports
        let path = FileCodec.resolve(url)
        readsUnderWay += 1
        Self.readQueue.async {
            let data = try? Data(contentsOf: path)
            Self.afterRead?(path)
            // Saved in another Plain: the user's own edits. Nothing to mark, and no agent wrote.
            let ownSave = SeenStore.isAsSaved(SeenStore.path(of: url))
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.readsUnderWay -= 1
                // The disk reported again while this was being read: what was read may be old
                // already. The read for that later report decides. Until then the reload stays
                // pending, from the same state of the text.
                guard report == self.diskReports else { return }
                self.reloadBeganAt = nil
                if let data, data == self.diskVersion, self.fileURL == url { self.noteRewrittenSame(data) }
                // Deleted, unreadable, not UTF-8 any more, or the very bytes Plain already has: nothing to do.
                guard let data, data != self.diskVersion, self.fileURL == url, FileCodec.decode(data) != nil else { return }
                // Typed while it was read: merged into the text as it is now, once the keys stop.
                guard !self.isDocumentEdited, self.content.generation == began,
                      self.editorController?.textView.hasMarkedText() != true else { return self.fileMayHaveChanged() }
                let place = self.editorController?.place()
                let selection = self.editorController?.textView.selectedRanges
                let before = self.content.snapshot()
                guard (try? self.load(data, name: url.lastPathComponent)) != nil else { return }
                self.updateChangeCount(.changeCleared)
                self.adoptFileDate()
                if !ownSave { self.noteWrittenElsewhere(before: before) }
                if let place { self.editorController?.restore(place, selection: selection) }
                if !ownSave { self.agentWrote() }
            }
        }
    }

    /// The file changed on disk and the tab has unsaved edits: the two are merged, line by line and
    /// word by word on lines both changed, from the version Plain last loaded or saved (see `LineMerge`).
    /// Nonconflicting disk changes go into the text as one undo step, "Changes from Disk". Conflicts
    /// keep the user's text and stay open for review. A save asks whether to keep any still open.
    /// The merge runs off the main thread. Typing during it starts it again with the updated text.
    private func mergeFromDisk(_ url: URL) {
        guard let base = diskVersion else { return }
        let mine = content.snapshot(), typed = content.generation, hasBOM = content.hasBOM
        // With conflicts open, the base is that version on disk with their lines as they were
        // before it: an open conflict is found again, a decided one is not.
        let conflictBase = mergeBase()
        // Once merged, the marks use this baseline and must leave the user's words unmarked.
        let baseline = editorController?.editor.baseline, yaml = content.isYAML
        let report = diskReports
        let path = FileCodec.resolve(url)
        readsUnderWay += 1
        Self.readQueue.async {
            let data = try? Data(contentsOf: path)
            Self.afterRead?(path)
            // As in a reload.
            let ownSave = SeenStore.isAsSaved(SeenStore.path(of: url))
            var merged: (edits: [LineMerge.Edit], conflicts: [LineMerge.Conflict])?
            var theirs: String?, writer: String?
            if let data, data != base, let old = FileCodec.decode(base), let new = FileCodec.decode(data),
               old.hasBOM == hasBOM, new.hasBOM == hasBOM {
                theirs = new.text
                merged = LineMerge.result(base: conflictBase ?? old.text, mine: mine, theirs: new.text, baseline: baseline, yaml: yaml)
                // The agent whose write this version is, by its text, for the words of the boxes.
                if merged?.conflicts.isEmpty == false {
                    let print = Handoff.fingerprint(new.text)
                    writer = Writers.records(of: SeenStore.path(of: url)).last { $0.fingerprint == print }?.agentName
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.readsUnderWay -= 1
                // A later report reads again; a save or a reload since made this one out of date.
                guard report == self.diskReports, self.fileURL == url, self.diskVersion == base else { return }
                // Deleted or unreadable: the text stays, as before. The very bytes Plain has: nothing changed.
                guard let data else { return }
                if data == base {
                    self.notMerged = false
                    return self.noteRewrittenSame(data)
                }
                // Typed since, or saved, or text being composed: again, from the text as it is now.
                guard self.content.generation == typed, self.isDocumentEdited,
                      self.editorController?.textView.hasMarkedText() != true,
                      self.editorController?.editor.baseline == baseline,
                      // A conflict decided meanwhile: the base is not the same.
                      self.mergeBase() == conflictBase else { return self.fileMayHaveChanged() }
                // Conflicts need a tab to show them in: without one, nothing is merged, as before.
                guard let merged, let theirs, merged.conflicts.isEmpty || self.editorController != nil else { return self.notMerged = true }
                let before = self.content.snapshot()
                if !ownSave { self.prepareMarksForMerge(before: before) }
                if !merged.edits.isEmpty, self.editorController?.editor.apply(merged.edits, undoName: "Changes from Disk") != true {
                    return self.notMerged = true
                }
                // Undone back to where it began, the text is still not the file's.
                self.updateChangeCount(.changeReadOtherContents)
                // A conflict keeps the user's text, with the version from disk in a box below.
                self.openConflicts(merged.conflicts, in: theirs, writer: writer)
                self.diskVersion = data
                self.adoptFileDate()
                self.noteMerged(theirs)
                if !ownSave { self.agentWrote() }
            }
        }
    }

    // MARK: Conflicts

    /// The version on disk the open conflicts were found against, in lines, and for each conflict
    /// its lines there and the base's lines.
    private var conflictDisk: [[UInt16]] = []
    private var conflictParts: [Int: (lines: Range<Int>, base: String)] = [:]
    private static var conflictCount = 0

    /// The conflicts of a merge, with their lines in `theirs`, the version on disk: shown, each
    /// as the user's lines with a box under them. The ones open before go.
    private func openConflicts(_ conflicts: [LineMerge.Conflict], in theirs: String?, writer: String? = nil) {
        // A conflict found again with the same lines on disk keeps the name of the agent that wrote them:
        // a later write elsewhere in the file may be another agent's.
        var named: [String: String?] = [:]
        for open in self.conflicts {
            let key = open.theirs + "\u{0}" + (conflictParts[open.id]?.base ?? "")
            if named[key] == nil { named[key] = open.writer }
        }
        conflictParts = [:]
        conflictDisk = theirs.map(LineMerge.lines) ?? []
        let shown = conflicts.map { conflict -> Conflict in
            Self.conflictCount += 1
            conflictParts[Self.conflictCount] = (conflict.theirLines, conflict.base)
            return Conflict(id: Self.conflictCount, range: conflict.range, theirs: conflict.theirs,
                            writer: named[conflict.theirs + "\u{0}" + conflict.base] ?? writer)
        }
        if let editor = editorController?.editor { editor.conflicts = shown }
    }

    /// The conflicts open in the tab. An undo may bring back one from before the last merge: it is
    /// not of the version on disk now, and goes.
    var conflicts: [Conflict] {
        guard let editor = editorController?.editor else { return [] }
        return editor.conflicts.filter { conflictParts[$0.id] != nil }
    }

    func conflictsChanged() {
        guard let editor = editorController?.editor else { return }
        let known = conflicts
        if known.count != editor.conflicts.count { editor.conflicts = known }
    }

    /// The base the next write is merged from while conflicts are open: the version on disk, with
    /// the lines of each open conflict as the base had them. nil with none open: the version on
    /// disk itself.
    func mergeBase() -> String? {
        let open = conflicts.compactMap { conflictParts[$0.id] }.sorted { $0.lines.lowerBound > $1.lines.lowerBound }
        guard !open.isEmpty else { return nil }
        var lines = conflictDisk
        for part in open where part.lines.upperBound <= lines.count {
            lines.replaceSubrange(part.lines, with: LineMerge.lines(part.base))
        }
        return String(decoding: Array(lines.joined()), as: UTF16.self)
    }

    // MARK: Reading

    override func read(from url: URL, ofType typeName: String) throws {
        content.isYAML = typeName == DocumentController.yamlType
        try load(try Data(contentsOf: url), name: url.lastPathComponent)
    }

    /// Every way of getting text into a document goes through here.
    func load(_ data: Data, name: String) throws {
        guard let file = FileCodec.decode(data) else { throw PlainError.notUTF8(name) }
        openConflicts([], in: nil)
        content.load(file.text, hasBOM: file.hasBOM)
        diskVersion = data
        if hasUndoManager { undoManager?.removeAllActions() }
    }

    // MARK: The Welcome tab

    /// The Welcome tab: an untitled tab holding the text bundled with the app. See `Welcome`.
    private var isWelcome = false
    var isWelcomeTab: Bool { isWelcome && fileURL == nil }

    /// Fills an untitled document with the Welcome text. That text is no version of a file: saved,
    /// it goes where the user says, as any untitled tab does.
    func loadWelcome(_ data: Data) throws {
        try load(data, name: "Welcome.md")
        diskVersion = nil
        isWelcome = true
    }

    override var displayName: String! {
        get { isWelcomeTab ? "Welcome" : super.displayName }
        set { super.displayName = newValue }
    }

    // MARK: Writing

    func bytesForSave() -> Data { FileCodec.encode(text: content.string, hasBOM: content.hasBOM) }

    /// Save As keeps the kind of file: Markdown stays Markdown, YAML stays YAML, and the panel
    /// shows no choice of format. Not read from `fileType`: NSDocument asks this to find a
    /// `fileType` it does not have yet.
    override func writableTypes(for saveOperation: NSDocument.SaveOperationType) -> [String] {
        [content.isYAML ? DocumentController.yamlType : DocumentController.markdownType]
    }

    /// A save keeps the file's own name. NSDocument puts the type's extension on the file at every
    /// save, so ⌘S on git's `COMMIT_EDITMSG`, shown as typed (YAML for macOS), wrote `COMMIT_EDITMSG.yml`.
    /// Save As still takes the type's.
    override func fileNameExtension(forType typeName: String, saveOperation: NSDocument.SaveOperationType) -> String? {
        guard saveOperation != .saveAsOperation, let url = fileURL else {
            return super.fileNameExtension(forType: typeName, saveOperation: saveOperation)
        }
        return url.pathExtension.isEmpty ? nil : url.pathExtension
    }

    /// What is at a path right now, compared with what Plain last loaded or saved.
    private enum OnDisk {
        case missing
        case same
        case different(Data)
        /// Something is there and it cannot be read: a version Plain has not seen.
        case unreadable
    }

    private func lookOnDisk(_ url: URL?) -> OnDisk {
        guard let url else { return .missing }
        let path = FileCodec.resolve(url).path
        var st = stat()
        switch FileCodec.presence(path, &st) {
        case .missing: return .missing
        case .unknown: return .unreadable
        case .present: break
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return .unreadable }
        return data == diskVersion ? .same : .different(data)
    }

    /// NSDocument has its own "changed by another application" alert, keyed on the file date.
    /// Plain asks its own question on the bytes, so the date is brought up to date first.
    private func adoptFileDate() {
        guard let url = fileURL,
              let date = try? FileManager.default.attributesOfItem(atPath: FileCodec.resolve(url).path)[.modificationDate] as? Date
        else { return }
        fileModificationDate = date
    }

    /// Save, the Save menu item, and Save in the close and quit dialogs all come through here.
    override func save(withDelegate delegate: Any?, didSave didSaveSelector: Selector?,
                       contextInfo: UnsafeMutableRawPointer?) {
        finishNoteDraft()
        // A move not seen yet (the disk reported it a moment ago, or its folder was moved): the
        // save goes to where the file is now.
        followIfMoved()
        // Ask once about open conflicts. Save with the user's lines, or cancel the save.
        if !conflicts.isEmpty {
            askToKeepMine(conflicts.count) { [self] keep in
                guard keep else { return report(didSave: false, to: delegate, didSaveSelector, contextInfo) }
                openConflicts([], in: nil)
                save(withDelegate: delegate, didSave: didSaveSelector, contextInfo: contextInfo)
            }
            return
        }
        // Anything but another readable version goes on to the write, which refuses what it must.
        // Another version is one Plain could not merge (the byte order mark, not UTF-8), or one
        // written a moment ago, not merged yet.
        guard case .different(let onDisk) = lookOnDisk(fileURL) else {
            saveNow(delegate, didSaveSelector, contextInfo)
            return
        }
        askWhichVersionWins { [self] choice in
            switch choice {
            case .cancel:
                report(didSave: false, to: delegate, didSaveSelector, contextInfo)
            case .keepMine:
                diskVersion = onDisk // seen now, and the user said to replace it
                noteOtherVersion(onDisk)
                saveNow(delegate, didSaveSelector, contextInfo)
            case .takeDisk:
                do {
                    let before = content.snapshot()
                    try load(onDisk, name: displayName)
                    updateChangeCount(.changeCleared)
                    adoptFileDate()
                    noteWrittenElsewhere(before: before)
                } catch {
                    presentError(error)
                }
                report(didSave: false, to: delegate, didSaveSelector, contextInfo)
            }
        }
    }

    /// The user leaves the tab, for another tab or app, or closes it, or quits: what they typed is saved,
    /// with no question. What needs a decision is left unsaved, for ⌘S, the close or the quit to ask about:
    /// a conflict, a version on disk Plain has not merged, a deleted file, a tab with no file. So is a
    /// save that fails, and a tab a `Plain --wait` waits on, where closing without a save calls off the
    /// commit. In a terminal pane, only ctrl+s saves.
    func saveOnLeaving() {
        guard pane == nil, !isWaitedOn, fileURL != nil, windowForSheet?.attachedSheet == nil else { return }
        editorController?.textView.closeNoteEditor(keepingRefused: true)
        followIfMoved()
        guard let url = fileURL, let type = fileType, conflicts.isEmpty, !notMerged,
              isDocumentEdited || bytesForSave() != diskVersion, case .same = lookOnDisk(url) else { return }
        // Typed and taken back: the file already holds this text, and is not touched. What is typed next
        // is an edit of its own, as after a save.
        if bytesForSave() == diskVersion {
            editorController?.textView.breakUndoCoalescing()
            return updateChangeCount(.changeCleared)
        }
        adoptFileDate()
        save(to: url, ofType: type, for: .saveOperation) { _ in }
    }

    private func saveNow(_ delegate: Any?, _ didSaveSelector: Selector?, _ contextInfo: UnsafeMutableRawPointer?) {
        adoptFileDate()
        // Straight to the file: on its way there NSDocument may ask in panels of its own.
        if pane != nil, let url = fileURL, let type = fileType {
            save(to: url, ofType: type, for: .saveOperation) { [self] error in
                if let error { presentError(error) }
                report(didSave: error == nil, to: delegate, didSaveSelector, contextInfo)
            }
            return
        }
        // A file that was deleted is written again where it was. NSDocument would ask for a new
        // place instead, so the save goes straight to that place. A file that was moved and
        // followed goes straight to its new place too.
        var missing = false
        if case .missing = lookOnDisk(fileURL) { missing = true }
        if let url = fileURL, let type = fileType, missing || hasMoved {
            save(to: url, ofType: type, for: .saveOperation, delegate: delegate,
                 didSave: didSaveSelector, contextInfo: contextInfo)
            return
        }
        super.save(withDelegate: delegate, didSave: didSaveSelector, contextInfo: contextInfo)
    }

    override func save(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType,
                       completionHandler: @escaping (Error?) -> Void) {
        writtenBytes = nil
        // What is typed next is an edit of its own, or the tab would still count as saved.
        editorController?.textView.breakUndoCoalescing()
        super.save(to: url, ofType: typeName, for: saveOperation) { [self] error in
            if error == nil, saveOperation != .saveToOperation, let written = writtenBytes {
                diskVersion = written
                hasMoved = false
                // Saved: no conflict is open, and none an undo would bring back.
                openConflicts([], in: nil)
            }
            writtenBytes = nil
            completionHandler(error)
        }
    }

    override func writeSafely(to url: URL, ofType typeName: String,
                              for saveOperation: NSDocument.SaveOperationType) throws {
        let bytes = bytesForSave()
        // Nor while a conflict with that version is open: ⌘S asks first (Keep Mine and Save closes them).
        if saveOperation == .saveOperation, !conflicts.isEmpty { throw PlainError.changedOnDisk(url.lastPathComponent) }
        // A plain Save may only replace the version Plain last loaded or saved. The file may have
        // changed since the question was asked: the write itself finds out, and then replaces nothing.
        // Save As replaces what the user picked in the panel.
        let allowed: FileCodec.Replacing = saveOperation == .saveOperation ? .version(diskVersion ?? Data()) : .anything
        try SeenStore.saving {
            // The version the save replaces, for what Plain remembers: someone else's if Plain did not save it.
            let replaced = (try? Data(contentsOf: FileCodec.resolve(url))).map { ($0, FileStamp.of(url)) }
            try FileCodec.writeAtomically(bytes, to: url, replacing: allowed)
            if saveOperation != .saveToOperation { noteSaved(bytes, to: url, replacing: replaced) }
        }
        writtenBytes = bytes
    }

    // MARK: The question

    enum Winner { case cancel, keepMine, takeDisk }

    private func askWhichVersionWins(_ answer: @escaping (Winner) -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "“\(displayName ?? "This file")” changed on disk since Plain last read it."
        alert.informativeText = "Your text is still here and nothing was written. Which version do you want to keep?"
        let cancel = alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Save My Version")
        alert.addButton(withTitle: "Load Disk Version")
        ask(alert, cancel: cancel) { response in
            switch response {
            case .alertSecondButtonReturn: answer(.keepMine)
            case .alertThirdButtonReturn: answer(.takeDisk)
            default: answer(.cancel)
            }
        }
    }

    /// Ask whether to save with the user's lines in every open conflict, or cancel the save.
    private func askToKeepMine(_ count: Int, _ answer: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = count == 1 ? "A conflict with the version on disk is still open."
            : "\(count) conflicts with the version on disk are still open."
        alert.informativeText = count == 1 ? "Save keeps your lines there and replaces the file on disk."
            : "Save keeps your lines in each of them and replaces the file on disk."
        let cancel = alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Keep Mine and Save")
        ask(alert, cancel: cancel) { answer($0 == .alertSecondButtonReturn) }
    }

    private func ask(_ alert: NSAlert, cancel: NSButton, _ handle: @escaping (NSApplication.ModalResponse) -> Void) {
        if let pane { return pane.ask(alert.messageText, alert.buttons.map(\.title), handle) }
        // Cancel is the default answer: Return gives it. A button holds one key, so Escape,
        // which a Cancel button normally has, goes through a button nobody sees.
        cancel.keyEquivalent = "\r"
        let escape = NSButton(title: "", target: cancel, action: #selector(NSButton.performClick(_:)))
        escape.keyEquivalent = "\u{1B}"
        escape.isBordered = false
        escape.frame = .zero
        alert.layout()
        alert.window.contentView?.addSubview(escape)
        if let window = windowForSheet {
            alert.beginSheetModal(for: window, completionHandler: handle)
        } else {
            handle(alert.runModal())
        }
    }

    /// Tells the caller of `save(withDelegate:...)` how it ended, the way NSDocument does:
    /// `- (void)document:(NSDocument *)doc didSave:(BOOL)didSave contextInfo:(void *)contextInfo`.
    private func report(didSave: Bool, to delegate: Any?, _ selector: Selector?,
                        _ contextInfo: UnsafeMutableRawPointer?) {
        guard let object = delegate as? NSObject, let selector, object.responds(to: selector) else { return }
        typealias Callback = @convention(c) (NSObject, Selector, NSDocument, Bool, UnsafeMutableRawPointer?) -> Void
        let implementation = object.method(for: selector)
        unsafeBitCast(implementation, to: Callback.self)(object, selector, self, didSave, contextInfo)
    }
}

extension DocumentController {
    // AppKit asks this before starting its review of unsaved documents on Quit.
    override var hasEditedDocuments: Bool {
        for case let document as Document in documents { document.finishNoteDraft() }
        return super.hasEditedDocuments
    }

    // Quit, before AppKit counts the documents to ask about.
    override func reviewUnsavedDocuments(withAlertTitle title: String?, cancellable: Bool, delegate: Any?,
                                         didReviewAllSelector: Selector?, contextInfo: UnsafeMutableRawPointer?) {
        for case let document as Document in documents { document.saveOnLeaving() }
        super.reviewUnsavedDocuments(withAlertTitle: title, cancellable: cancellable, delegate: delegate,
                                     didReviewAllSelector: didReviewAllSelector, contextInfo: contextInfo)
    }
}
