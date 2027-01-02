import AppKit
import PlainKit

/// The Settings window in each state of its drawings, with a made-up home.
extension Tour {
    func settings() async {
        await driver.closeAll()
        let home = MadeUpHome(driver.folder.appendingPathComponent("tour/home"))
        let setDefaultApp = DefaultApp.set
        defer {
            home.putBack()
            DefaultApp.set = setDefaultApp
            SettingsWindow.shown?.window.close()
        }
        Fonts.choose(.sans)
        Fonts.resize(to: 14)
        PlainEditorView.showsContents = true
        defer {
            Fonts.choose(.mono)
            Fonts.resize(to: Theme.actualSize)
            PlainEditorView.showsContents = false
        }
        home.accounts([".claude", ".claude-work", ".codex"])
        SettingsWindow.show()
        guard let settings = SettingsWindow.shown else { return miss("settings-general", "no window") }
        let agents = settings.agents

        func shootBoth(_ slug: String, _ what: String) async {
            await driver.pause(0.6)
            shoot(slug, what)
            await appearance(true)
            shoot(slug + "-dark", "The same, dark")
            await appearance(false)
        }

        await shootBoth("settings-general", "Settings > General")
        // The menu of the Font row: as it opens, with a name typed, and with the chosen one far down.
        let chosen = Theme.face
        for (slug, face, typed, what) in [("fonts", chosen, "", "opened"), ("fonts-typed", chosen, "mon", "with mon typed"), ("fonts-chosen", .family("Georgia"), "", "opened on Georgia")] {
            Fonts.choose(face)
            SettingsWindow.showFonts()
            await driver.until(3) { settings.window.childWindows?.contains { $0.isVisible } == true && !FontFamilies.shared.all.isEmpty }
            await driver.pause(0.5)
            await driver.type(typed)
            await shootBoth(slug, "Settings > General > Font, \(what)")
            settings.general.showsFonts = false
            await driver.until(2) { settings.window.childWindows?.contains { $0.isVisible } != true }
        }
        Fonts.choose(chosen)
        let gate = DispatchSemaphore(value: 0)
        DefaultApp.set = { _ in await DispatchQueue.global().run { gate.wait() }; throw CocoaError(.fileWriteNoPermission) }
        settings.general.usePlain(for: .yml)
        await shootBoth("settings-general-changing", "Settings > General: macOS is asked to open YAML files in Plain")
        gate.signal()
        await driver.until(3) { settings.general.answer != nil }
        await shootBoth("settings-general-refused", "Settings > General: macOS said no")

        // As drawn: one ready, one to set up, one to finish, the other Mac connected.
        RemoteOrigin.setOtherMac(("air", "MacBook Air", "MacBook-Air"))
        for account in AgentHooks.accounts() where account.folder.lastPathComponent != ".claude-work" { _ = AgentHooks.add(to: account) }
        settings.selectedTabViewItemIndex = 1
        await driver.until(3) { agents.accounts?.count == 3 && agents.isReachable == true }
        await shootBoth("settings-agents", "Settings > Agents")
        if let button = await driver.elements(in: settings.window).first(where: { $0.name.hasPrefix("More for Claude Code") }) {
            await menu("settings-agents-menu", "Settings > Agents: what … holds", at: button.center, in: settings.window)
        } else {
            miss("settings-agents-menu", "no …")
        }

        agents.editsOtherMac = true
        await driver.until(3) { settings.window.attachedSheet != nil }
        await shootBoth("settings-agents-sheet", "Settings > Agents: Edit…")
        agents.editsOtherMac = false
        await driver.until(3) { settings.window.attachedSheet == nil }

        home.hasRex = false
        home.write(".claude-work/settings.json", "{ not JSON")
        agents.setOtherMac(nil)
        agents.read()
        await driver.pause(0.5)
        // Its work waits: the spinner stays.
        agents.queue.async { gate.wait() }
        if let codex = agents.accounts?.last { agents.change(codex, AgentHooks.remove) }
        await shootBoth("settings-agents-other-states", "Settings > Agents: needs Rex, a file Plain cannot read, one at work, no other Mac")
        gate.signal()
        await driver.until(3) { agents.answer != nil }
        await shootBoth("settings-agents-answer", "Settings > Agents: what the last click answered")

        home.hasRex = true
        home.sshReaches = false
        home.accounts(["home", "lab", "club", "play", "two", "three"].flatMap { [".claude-\($0)", ".codex-\($0)"] })
        agents.setOtherMac(("studio", "Mac Studio", "studio"))
        settings.selectedTabViewItemIndex = 0
        settings.selectedTabViewItemIndex = 1
        await driver.until(3) { agents.accounts?.count == 15 && agents.isReachable == false }
        await shootBoth("settings-agents-many", "Settings > Agents: fifteen accounts, the other Mac not reachable")
        try? FileManager.default.removeItem(at: home.folder)
        agents.read()
        await driver.until(3) { agents.accounts?.isEmpty == true }
        await shootBoth("settings-agents-none", "Settings > Agents: no agent found")

        home.hasRex = false
        settings.selectedTabViewItemIndex = 2
        await shootBoth("settings-apps-none", "Settings > Apps: no app found")
        home.hasRex = true
        settings.apps.read()
        await shootBoth("settings-apps-add", "Settings > Apps: Rex, without Plain")
        settings.apps.change(.rex, RexPlugin.add)
        await driver.until(5) { settings.apps.answer != nil }
        await shootBoth("settings-apps-answer", "Settings > Apps: Plain was just added to Rex")
        settings.selectedTabViewItemIndex = 0
        settings.selectedTabViewItemIndex = 2
        await shootBoth("settings-apps", "Settings > Apps: Plain is in Rex")
        _ = RexPlugin.remove()
        home.rexRevision = 3
        settings.apps.change(.rex, RexPlugin.add)
        await driver.until(5) { settings.apps.answer != nil }
        await shootBoth("settings-apps-refused", "Settings > Apps: this Rex is too old")

        // As drawn: Plain in VS Code, not in Cursor, and the terminal command there.
        home.rexRevision = 20
        _ = RexPlugin.add()
        for app in ["Visual Studio Code", "Cursor"] { home.write("Applications/\(app).app/Contents/Info.plist", "") }
        home.write(".vscode/extensions/extensions.json", #"[{"identifier":{"id":"clementrog.plain"},"relativeLocation":"clementrog.plain"}]"#)
        home.write(".local/bin/plain", "#!/bin/sh\n# Plain in a terminal.")
        settings.selectedTabViewItemIndex = 0
        settings.selectedTabViewItemIndex = 2
        await shootBoth("settings-apps-all", "Settings > Apps: Rex, VS Code, Cursor and the terminal command")
    }
}
