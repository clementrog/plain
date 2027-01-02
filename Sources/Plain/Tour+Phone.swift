import AppKit

/// Settings > iPhone in each state of its drawings, and in those only said in words. With a made-up home and stand-ins.
extension Tour {
    func phone() async {
        await driver.closeAll()
        func shootBoth(_ slug: String, _ what: String) async {
            await driver.pause(0.6)
            shoot(slug, "Settings > iPhone: " + what)
            await appearance(true)
            shoot(slug + "-dark", "The same, dark")
            await appearance(false)
        }
        SettingsWindow.show()
        guard let settings = SettingsWindow.shown else { return miss("settings-iphone", "no window") }
        let phone = settings.phone
        defer { settings.window.close() }
        func read(_ done: @escaping (PhoneBridge.State) -> Bool) async {
            phone.answer = nil
            phone.read()
            await driver.until(12) { phone.state.map(done) == true }
        }
        settings.selectedTabViewItemIndex = 3
        await shootBoth("settings-iphone-dev", "Plain Dev, which leaves this Mac alone")

        let mac = MadeUpBridge(driver.folder.appendingPathComponent("tour/phone-home"))
        defer { mac.putBack() }
        for name in ["projects", "clients", ".claude/plans"] { try? FileManager.default.createDirectory(at: mac.file(name), withIntermediateDirectories: true) }
        mac.hasTailscale = false
        await read { $0.tailscale == .missing }
        await shootBoth("settings-iphone-no-tailscale", "without Tailscale")
        mac.hasTailscale = true
        mac.backend = "NeedsLogin"
        await read { $0.tailscale == .signedOut }
        await shootBoth("settings-iphone-signed-out", "Tailscale signed out")
        mac.backend = "Running"
        await read { $0.tailscale != .signedOut }
        await shootBoth("settings-iphone-off", "off")
        mac.hold()
        phone.turn(true)
        await shootBoth("settings-iphone-turning", "being turned on")
        mac.letGo()
        await driver.until(12) { phone.state?.code != nil }
        await shootBoth("settings-iphone-no-folder", "on for the first time, no folder yet")
        mac.chooseFolders()
        await read { $0.folders.count == 3 }
        await shootBoth("settings-iphone", "on")
        phone.showsText = true
        await driver.until(3) { settings.window.attachedSheet != nil }
        await shootBoth("settings-iphone-text", "Show as Text…")
        phone.showsText = false
        await driver.until(3) { settings.window.attachedSheet == nil }
        phone.asksForNewCode = true
        await driver.until(3) { settings.window.attachedSheet != nil }
        await shootBoth("settings-iphone-new-code", "New Code… asks first")
        phone.asksForNewCode = false
        await driver.until(3) { settings.window.attachedSheet == nil }
        try? FileManager.default.removeItem(at: mac.file("clients"))
        let long = mac.file("Library/Mobile Documents/com~apple~CloudDocs/Work in progress/Notes for the spring review")
        try? FileManager.default.createDirectory(at: long, withIntermediateDirectories: true)
        phone.change { _ = PhoneBridge.add(long); return PhoneBridge.makeNewCode() }
        await driver.until(5) { phone.answer != nil && phone.state?.folders.count == 4 }
        await shootBoth("settings-iphone-folders", "a new code, a folder that is gone, one with a long name")
        mac.backend = "Stopped"
        await read { $0.tailscale == .off }
        await shootBoth("settings-iphone-on-tailscale-off", "on, with Tailscale off")
        mac.backend = "Running"
        mac.agentAnswers = false
        await read { $0.trouble != nil }
        await shootBoth("settings-iphone-trouble", "on, and the helper does not answer")
        mac.agentAnswers = true
        mac.backend = "Stopped"
        await read { $0.tailscale == .off }
        phone.turn(false)
        await driver.until(12) { phone.state?.isOn == false && phone.turning == nil }
        await shootBoth("settings-iphone-port-left", "turned off while Tailscale is off")
        mac.backend = "Running"
        await read { !$0.portIsLeft }
        mac.wantsYes = true
        phone.turn(true)
        await driver.until(12) { phone.answer != nil }
        await shootBoth("settings-iphone-yes", "Tailscale wants a yes on its site first")
    }
}
