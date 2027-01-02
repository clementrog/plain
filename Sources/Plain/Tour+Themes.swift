import AppKit
import PlainKit

/// `Plain --tour <folder> <elements.md> themes`: what a theme colours, in each theme, light and dark. Each state is
/// reached once and the theme changes under it, as it does when View > Theme is used.
extension Tour {
    private static let before = """
    # Launch plan

    We ship the first build to ten people on Monday, then wait a week for their answers. The [list](https://example.com) is in the shared folder.

    ## Steps

    - [x] Write the release notes
    - [ ] Build and sign the app
    - [ ] Send the link

    The old pricing page stays up until the new one is reviewed.

    ## Who does what

    | Step | Owner | When |
    |---|---|---|
    | Build | Maya | Monday |
    | Notes | Sam | Tuesday |

    > Ask before the price changes.

    ```sh
    ./build.sh --release
    ```

    ## After

    Read the `crash reports` each evening.

    """

    private static var after: String {
        before.replacingOccurrences(of: "ten people", with: "twenty people")
            .replacingOccurrences(of: "Build and sign the app", with: "Build, sign and notarize the app")
            .replacingOccurrences(of: "The old pricing page stays up until the new one is reviewed.\n\n", with: "")
            .replacingOccurrences(of: "Tuesday", with: "Wednesday")
            .replacingOccurrences(of: "shared folder.", with: "shared folder." + Notes.comment("Is twenty enough? Ask Sam."))
            .replacingOccurrences(of: "price changes.", with: "price changes." + Notes.comment("Say who to ask, and by when."))
    }

    /// The state, in each theme, light then dark. A popover closes when the colours change: `again` opens it.
    private func each(_ slug: String, _ what: String, again: (() async -> Void)? = nil, _ reached: () -> Bool) async {
        for (id, name, _) in Looks.themes {
            for appearance in [Looks.Appearance.light, .dark] {
                Looks.choose(theme: id)
                Looks.choose(appearance)
                await again?()
                await driver.pause(0.35)
                let full = "\(slug)-\(id.isEmpty ? "plain" : id)-\(appearance.rawValue)"
                if reached() { shoot(full, "\(what): \(name), \(appearance.rawValue)") } else { miss(full, "the state went") }
            }
        }
        Looks.choose(theme: "")
        Looks.choose(.light)
    }

    func themes() async {
        let url = driver.write("tour/launch-plan.md", Self.before), other = driver.write("tour/notes.md", "# Notes\n\nOne.\n")
        guard let plan = await driver.open(url), let back = await driver.open(other), let window = driver.window(plan) else {
            return miss("theme", "the files did not open")
        }
        driver.rewrite(other, "# Notes\n\nOne.\nTwo.\nThree.\n", byRename: true)
        await driver.until(4) { self.driver.editor(back).changeCount > 0 && self.driver.editor(back).changeMarks.isCurrent }
        back.editorController?.showChanges()
        await front(plan)
        window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: 1200, height: 800)), display: true)
        await caret(at: 0, in: plan)
        let text = Self.after
        driver.rewrite(url, text, byRename: true)
        await driver.until(4) { plan.content.string == text && self.driver.editor(plan).changeMarks.isCurrent }
        let view = driver.textView(plan)

        PlainEditorView.showsContents = true
        await each("note", "Changes, notes, a table, code, tasks, the contents card and two tabs") {
            driver.editor(plan).changeCount > 0 && driver.editor(plan).contentsCard?.isHidden == false
        }
        PlainEditorView.showsContents = false

        await driver.press("m", [.control, .command])
        await driver.until(2) { view.noteMarks.margin.frames.count == 2 }
        if let mark = view.noteMarks.visibleMarks().first?.mark {
            await hover(at: view.convert(NSPoint(x: mark.midX, y: mark.midY), to: nil), in: plan)
        }
        await each("margin", "The notes in the margin, the first under the pointer") { view.noteMarks.margin.frames.count == 2 }
        Notes.restoreMargin(from: nil)
        await hover(at: NSPoint(x: 5, y: 5), in: plan)

        await each("card", "A note open in its card over the dimmed page", again: {
            await self.driver.press(.escape)
            await self.driver.until(2) { Notes.field == nil && !self.driver.editor(plan).subviews.contains { $0 is NoteDim } }
            guard let mark = view.noteMarks.visibleMarks().first?.mark else { return }
            await self.driver.click(at: view.convert(NSPoint(x: mark.midX, y: mark.midY), to: nil), in: window)
            await self.driver.until(2) { Notes.field?.isShown == true }
        }) { Notes.field?.isShown == true }
        await driver.press(.escape)
        await driver.until(2) { Notes.field == nil }
        await front(plan)
        await caret(at: 0, in: plan)

        await driver.press(keyCode: 5, [.maskCommand, .maskAlternate])
        await each("change", "⌥⌘G: the change in focus, its old words, the bar under it") { driver.editor(plan).changeMarks.cardActive }
        if let counts = plan.editorController?.countsInWindow {
            await driver.click(at: NSPoint(x: counts.midX, y: counts.midY), in: window)
        }
        await driver.pause(0.45)
        await each("panel", "The changes panel") { plan.editorController?.reviewPanel != nil }
        plan.editorController?.closeReviewPanel(animated: false)
        await driver.drain()

        await caret(at: 0, in: plan)
        await driver.press(keyCode: 40, [.maskCommand])
        await driver.until(2) { Commands.shown?.isShown == true }
        await each("palette", "⌘K") { Commands.shown?.isShown == true }
        await driver.press(.escape)
        await driver.until(2) { Commands.shown?.isShown != true }

        await caret(at: (plan.content.string as NSString).length, in: plan)
        await driver.type("/")
        await driver.until(2) { self.driver.editor(plan).slash != nil }
        await each("slash", "/ at the start of a line") { driver.editor(plan).slash != nil }
        await driver.press(.escape)
        await close(plan)
        await close(back)

        let conflictURL = driver.write("tour/conflict.md", Self.before)
        guard let conflict = await driver.open(conflictURL) else { return miss("conflict", "conflict.md did not open") }
        await front(conflict)
        await caret(at: driver.index(of: "Monday", in: conflict), in: conflict)
        await driver.type("next ")
        let theirs = Self.before.replacingOccurrences(of: "on Monday", with: "on Tuesday")
        Writers.append([WriterRecord(path: SeenStore.path(of: conflictURL), agent: "claude", session: "tour", cwd: "/tmp",
                                     time: Date().timeIntervalSince1970, fingerprint: Handoff.fingerprint(theirs))])
        driver.rewrite(conflictURL, theirs, byRename: true)
        await driver.until(4) { conflict.conflicts.count == 1 }
        driver.editor(conflict).nextConflict(nil)
        await each("conflict", "A conflict, its box in front") { driver.editor(conflict).conflictBoxes.active != nil }
        await close(conflict)

        // Settings and its tiles keep the Mac's look, in the appearance chosen.
        SettingsWindow.show()
        guard let settings = SettingsWindow.shown else { return miss("settings", "no window") }
        for (theme, appearance) in [("tokyo-night", Looks.Appearance.dark), ("gruvbox", .light)] {
            Looks.choose(theme: theme)
            Looks.choose(appearance)
            await driver.pause(0.6)
            shoot("settings-\(theme)", "Settings > General in \(theme), \(appearance.rawValue)")
            var tiles: NSWindow? { settings.window.childWindows?.first { $0.isVisible } }
            _ = await driver.click("Theme", in: settings.window)
            await driver.until(3) { tiles != nil }
            await driver.pause(0.6)
            if tiles != nil { shoot("settings-\(theme)-tiles", "The Theme row open: a tile per theme") } else { miss("settings-\(theme)-tiles", "no tiles") }
            await driver.press(.escape)
            await driver.until(2) { tiles == nil }
        }
        settings.window.close()
        Looks.choose(theme: "")
        Looks.choose(.automatic)
    }
}
