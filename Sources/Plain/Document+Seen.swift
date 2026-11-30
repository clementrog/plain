import AppKit
import PlainKit

/// What changed since the user last saw a file, and which saves were the user's. See `SeenStore`.
/// Only a document shown in a tab is remembered: a check that loads a file with no window never is.
/// The store is read and written on its own queue, in order: opening a tab never waits for it.
extension Document {
    private var editor: PlainEditorView? { editorController?.editor }

    /// Opened in a tab: the marks of what changed since the text the user last saw, a moment after
    /// the text shows. A file never shown before opens with none, and is remembered from now on.
    func rememberOnOpen() {
        guard let url = fileURL, editor != nil else { return }
        let text = content.snapshot()
        guard SeenStore.fits(text) else { return }
        let path = SeenStore.path(of: url)
        seenPath = path
        let stamp = FileStamp.of(url)
        SeenStore.queue.async { [weak self] in
            let seen = SeenStore.read(path)?.seen
            SeenStore.update(path, creating: text) { entry in
                // Not as Plain last saved it: this version was written by someone else.
                if !SeenStore.same(entry.saved, text) || stamp == nil || entry.savedStamp != stamp { entry.other = text }
                entry.unsaved = nil
            }
            self?.findWriter(path)
            guard let seen, !SeenStore.same(seen, text), SeenStore.fits(seen) else { return }
            DispatchQueue.main.async { self?.editor?.baseline = seen }
        }
    }

    /// Who wrote the version on disk Plain last read from someone else, as the agents' hook
    /// recorded it: "claude", "codex", or nil when no record matches it ("Changed on disk"). Run on
    /// the store's queue, after the entry was updated.
    private func findWriter(_ path: String) {
        let other = SeenStore.read(path)?.other
        let print = other.map(Handoff.fingerprint)
        let agent = print.flatMap { print in Writers.records(of: path).last { $0.fingerprint == print }?.agent }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.writerAgent != agent else { return }
            self.writerAgent = agent
            self.editorController?.showChanges()
        }
    }

    /// Keep on one change: the baseline that holds it is the text last seen.
    func noteKept(_ baseline: String) {
        guard let path = seenPath, SeenStore.fits(baseline) else { return }
        SeenStore.queue.async { SeenStore.update(path, creating: baseline) { $0.seen = baseline } }
    }

    /// The file was rewritten by someone else and the tab reloaded: the marks stay since what the
    /// user last saw, and show the new changes too.
    func noteWrittenElsewhere(before: String) {
        let text = content.snapshot()
        guard let path = seenPath else { return rememberOnOpen() }
        guard SeenStore.fits(text) else {
            editor?.baseline = nil
            return
        }
        SeenStore.queue.async { [weak self] in
            SeenStore.update(path) { $0.other = text }
            self?.findWriter(path)
        }
        if editor?.baseline == nil, !SeenStore.same(before, text), SeenStore.fits(before) { editor?.baseline = before }
    }

    /// A write on disk is about to be merged into the unsaved edits: with no marks yet, they will
    /// show what the merge brings, since the text the tab held before it.
    func prepareMarksForMerge(before: String) {
        guard seenPath != nil, editor?.baseline == nil, SeenStore.fits(before) else { return }
        editor?.baseline = before
    }

    /// Merged into the unsaved edits: that version on disk is the last one someone else wrote. The
    /// marks show its changes; the user's edits are not among them.
    func noteMerged(_ theirs: String) {
        guard SeenStore.fits(content.string) else {
            editor?.baseline = nil
            return
        }
        guard let path = seenPath, SeenStore.fits(theirs) else { return }
        SeenStore.queue.async { [weak self] in
            SeenStore.update(path) { $0.other = theirs }
            self?.findWriter(path)
        }
    }

    /// The file was written again with the very bytes the tab holds, so it did not reload. If that
    /// was not Plain's own save, someone else wrote this version.
    func noteRewrittenSame(_ data: Data) {
        guard let path = seenPath, let url = fileURL else { return }
        let stamp = FileStamp.of(url)
        SeenStore.queue.async {
            guard let text = FileCodec.decode(data)?.text, SeenStore.fits(text) else { return }
            SeenStore.update(path) { entry in
                if stamp == nil || entry.savedStamp != stamp { entry.other = text }
            }
        }
    }

    /// The user chose to save over a version someone else wrote: that version was the last one.
    func noteOtherVersion(_ data: Data) {
        guard let path = seenPath else { return }
        SeenStore.queue.async {
            guard let text = FileCodec.decode(data)?.text, SeenStore.fits(text) else { return }
            SeenStore.update(path) { $0.other = text }
        }
    }

    /// Saved by Plain, so by the user. Saved As to a new place: remembered from now on, as seen. The
    /// file a save replaced is the last version someone else wrote, unless it is Plain's last save,
    /// by text and by stamp: an agent may have written the same bytes again while the tab had edits.
    func noteSaved(_ bytes: Data, to url: URL, replacing replaced: (data: Data, stamp: FileStamp?)?) {
        let path = SeenStore.path(of: url)
        let moved = path != seenPath
        seenPath = path
        let stamp = FileStamp.of(url)
        SeenStore.queue.async {
            guard let text = FileCodec.decode(bytes)?.text, SeenStore.fits(text) else { return }
            if moved { SeenStore.update(path, creating: text) { _ in } }
            let before = replaced.flatMap { FileCodec.decode($0.data)?.text }
            SeenStore.update(path) { entry in
                let plainSavedIt = SeenStore.same(entry.saved, before) && entry.savedStamp != nil && entry.savedStamp == replaced?.stamp
                if let before, SeenStore.fits(before), !plainSavedIt { entry.other = before }
                entry.saved = text
                entry.savedStamp = stamp
                entry.unsaved = nil
            }
        }
    }

    /// Followed to a new place: what Plain remembers goes with it.
    func noteMoved(to url: URL) {
        guard let old = seenPath else { return }
        let new = SeenStore.path(of: url)
        seenPath = new
        SeenStore.queue.async { SeenStore.move(from: old, to: new) }
    }

    /// Keep All: no more marks, and the text as it is now is the one last seen.
    @objc func markAsSeen(_ sender: Any?) {
        // With the review panel open, it acts only on the changes it shows: it checks, then keeps all.
        if let panel = editorController?.reviewPanel { return panel.keepAll() }
        keepAll()
    }

    /// Keep All itself, once checked: every change is seen. With the review panel open, the page
    /// answers green before the marks go.
    func keepAll() {
        editorController?.reviewPanel?.playKeepAll()
        editor?.baseline = nil
        let text = content.snapshot()
        guard let path = seenPath, SeenStore.fits(text) else { return }
        SeenStore.queue.async { SeenStore.update(path, creating: text) { $0.seen = text } }
    }

    /// Closing the tab and quitting count as seen: the text on disk at that moment.
    func noteSeenOnDisk() {
        // Read now: an agent may write the file a moment after.
        guard let path = seenPath, let url = fileURL, let data = try? Data(contentsOf: FileCodec.resolve(url)) else { return }
        SeenStore.queue.async {
            guard let text = FileCodec.decode(data)?.text, SeenStore.fits(text) else { return }
            SeenStore.update(path, creating: text) { entry in
                entry.seen = text
                entry.unsaved = nil
            }
        }
    }

    /// For `Plain --changes`: whether a tab holds edits that are not on disk.
    func noteEditedState(was: Bool) {
        guard let path = seenPath, was != isDocumentEdited else { return }
        let edited = isDocumentEdited
        SeenStore.queue.async { SeenStore.update(path) { $0.unsaved = edited ? true : nil } }
    }
}
