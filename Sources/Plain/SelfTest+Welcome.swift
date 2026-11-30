import AppKit
import PlainKit

/// The Welcome tab, the first time Plain starts with no file, and from the Help menu.
extension SelfTest {
    func testWelcome() async {
        // A defaults domain of its own: the first time is the first time for this test only.
        let suite = "plain-selftest-welcome-\(UUID().uuidString.prefix(8))"
        guard let defaults = UserDefaults(suiteName: suite) else { return }
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = Bundle.main.url(forResource: "Welcome", withExtension: "md")
        let bundled = source.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        let sourceBefore = source.flatMap(stamp)
        func listing() -> Set<String> { Set(FileManager.default.enumerator(atPath: folder.path)?.allObjects as? [String] ?? []) }
        let filesBefore = listing()

        let first = Welcome.showIfFirstTime(in: defaults)
        await until(2) { self.documents.first?.editorController?.window?.isVisible == true }
        await drain()
        let opened = documents
        check("welcome: the first time, one Welcome tab opens and the first time is marked",
              first && opened.count == 1 && defaults.bool(forKey: Welcome.shownKey),
              "opened \(first), documents \(opened.count)")
        guard let welcome = opened.first, opened.count == 1 else { return }
        check("welcome: it is untitled, named Welcome, holds the bundled text, is not edited and has the keyboard",
              welcome.fileURL == nil && welcome.displayName == "Welcome" && !bundled.isEmpty
                && welcome.content.snapshot() == bundled && !welcome.isDocumentEdited
                && NSApp.keyWindow === window(welcome),
              "name \(welcome.displayName ?? "?"), edited \(welcome.isDocumentEdited), "
                + "\(welcome.content.snapshot().count) of \(bundled.count) characters, key \(String(describing: NSApp.keyWindow?.title))")

        let second = Welcome.showIfFirstTime(in: defaults)
        await drain()
        check("welcome: the second time, nothing opens", !second && documents.count == 1, "documents \(documents.count)")

        // Help > Welcome to Plain selects it when it is open...
        let url = write("welcome/other.md", "Another file.\n")
        let otherBefore = stamp(url)
        guard let other = await open(url) else {
            check("welcome: another file opens", false)
            return
        }
        check("welcome: another file's tab is in front", NSApp.keyWindow === window(other))
        let chosen = await choose("Welcome to Plain", in: "Help")
        await until(2) { NSApp.keyWindow === self.window(welcome) }
        check("welcome: Help > Welcome to Plain selects the open Welcome tab",
              chosen && NSApp.keyWindow === window(welcome) && documents.count == 2, "documents \(documents.count)")

        // ...⌘W closes it without a question while it is not edited...
        await press("w", [.command])
        await until(2) { !self.documents.contains { $0 === welcome } }
        check("welcome: ⌘W closes it without a question",
              !documents.contains { $0 === welcome } && NSApp.modalWindow == nil && window(other)?.attachedSheet == nil,
              "documents \(documents.map { $0.displayName ?? "?" })")

        // ...and Help > Welcome to Plain opens it again when it is closed.
        _ = await choose("Welcome to Plain", in: "Help")
        await until(2) { self.documents.contains { $0.isWelcomeTab } }
        let again = documents.filter { $0.isWelcomeTab }
        check("welcome: Help > Welcome to Plain opens it again when it is closed",
              again.count == 1 && documents.count == 2 && again.first?.content.snapshot() == bundled
                && NSApp.keyWindow === again.first.flatMap(window),
              "documents \(documents.map { $0.displayName ?? "?" })")

        let written = listing().subtracting(filesBefore)
        check("welcome: no file is written",
              written == ["welcome", "welcome/other.md"] && stamp(url) == otherBefore
                && source.flatMap(stamp) == sourceBefore && again.first?.fileURL == nil,
              "\(written)")
    }
}
