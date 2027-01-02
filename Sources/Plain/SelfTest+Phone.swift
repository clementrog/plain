import AppKit
import CoreImage

extension SelfTest {
    /// What a camera reads on the window, as it is on the screen.
    private func scanned(_ window: NSWindow) -> String? {
        var pointer = UnsafeRawPointer(bitPattern: UInt(window.windowNumber))
        guard let array = CFArrayCreate(nil, &pointer, 1, nil),
              let image = Tour.fromArray?(.null, array, [.bestResolution])?.takeRetainedValue() else { return nil }
        let reader = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        return (reader?.features(in: CIImage(cgImage: image)).first as? CIQRCodeFeature)?.messageString
    }

    /// Settings > iPhone, by clicks, with stand-ins for launchctl, Tailscale and the bridge.
    func testPhone() async {
        let mac = MadeUpBridge(folder.appendingPathComponent("phone/home"))
        defer {
            mac.putBack()
            SettingsWindow.shown?.window.close()
        }
        try? FileManager.default.createDirectory(at: mac.file("projects"), withIntermediateDirectories: true)
        mac.hasTailscale = false
        await press(",", [.command])
        guard let settings = SettingsWindow.shown else { return check("phone: Settings opens", false) }
        let window = settings.window, phone = settings.phone, name = "Open this Mac's files on your iPhone"
        await until(2) { window.isKeyWindow }
        check("phone: nothing is asked before the tab shows", mac.commands.isEmpty)
        settings.selectedTabViewItemIndex = 3
        await until(3) { phone.state != nil }
        func control(_ name: String) async -> Element? {
            await elements(in: window).first { $0.name == name && $0.role != "AXStaticText" && $0.role != "AXHeading" }
        }
        let missing = await shows("Not on this Mac", in: window), get = await control("Get Tailscale…") != nil
        _ = await click(name, in: window)
        await drain()
        check("phone: without Tailscale it says so, with where to get it, and the switch does nothing",
              missing && get && phone.turning == nil && !PhoneBridge.isOn)
        mac.hasTailscale = true
        mac.backend = "NeedsLogin"
        phone.read()
        await until(3) { phone.state?.tailscale == .signedOut }
        check("phone: signed out is said", await shows("Signed out", in: window))
        mac.backend = "Running"
        phone.read()
        await until(3) { if case .on = phone.state?.tailscale { true } else { false } }
        let ready = await shows("Tailscale", in: window)
        check("phone: with Tailscale ready its row goes", !ready)

        _ = await click(name, in: window)
        await until(15) { phone.turning == nil && phone.state?.code != nil }
        await pause(0.5)
        let value = await control(name)?.value
        check("phone: one click turns it on", mac.hasAgent && value == "1", "\(value ?? "no switch") \(phone.answer?.words ?? "")")
        let read = scanned(window)
        check("phone: a camera reads the code on the screen", read != nil && read == phone.state?.code, read == nil ? "nothing read" : "another text")

        let add = await control("Add Folder…") != nil
        check("phone: no folder is open to the iPhone until one is added", phone.state?.folders.isEmpty == true && add)
        mac.chooseFolders()
        phone.read()
        await until(3) { phone.state?.folders.count == 3 }

        _ = await click("Show as Text…", in: window)
        await until(3) { window.attachedSheet?.isKeyWindow == true }
        await press(.returnKey)
        await drain()
        let copied = NSPasteboard.general.string(forType: .string)
        check("phone: Show as Text…, Return copies the same code", window.attachedSheet != nil && copied != nil && copied == phone.state?.code)
        NSPasteboard.general.clearContents()
        await press(.escape)
        await until(3) { window.attachedSheet == nil }

        let before = phone.state?.code
        func ask() async -> NSWindow? {
            _ = await click("New Code…", in: window)
            await until(3) { window.attachedSheet?.isKeyWindow == true }
            return window.attachedSheet
        }
        var asked = await ask() != nil
        await press(.escape)
        await until(3) { window.attachedSheet == nil }
        check("phone: New Code… asks, and Escape keeps the code", asked && phone.state?.code == before && PhoneBridge.read().code == before)
        if let sheet = await ask() {
            asked = await elements(in: sheet).contains { $0.value == "Every iPhone paired with this Mac will need to scan the new code." }
            _ = await click("New Code", in: sheet)
        }
        await until(5) { phone.answer != nil }
        await pause(0.5)
        check("phone: the new code is on the screen, and says who it cuts off",
              asked && phone.state?.code != before && phone.state?.code?.hasSuffix(mac.token) == true && scanned(window) == phone.state?.code)

        let items = await choose("Remove", from: "More for ~/clients", in: window)
        await until(3) { phone.state?.folders.count == 2 }
        check("phone: … > Remove takes a folder out", items == ["Remove"] && phone.state?.folders.map(\.name) == ["~/projects", "~/.claude/plans"],
              "\(items) \(phone.state?.folders.map(\.name) ?? [])")
        check("phone: a folder that is not there is said to be", await shows("Not found", in: window))
        _ = await click("Add Folder…", in: window)
        await until(5) { window.attachedSheet is NSOpenPanel }
        // The panel is another program's, out of reach of this test's keys: it is closed here as Cancel closes it.
        let panel = window.attachedSheet as? NSOpenPanel
        check("phone: Add Folder… asks for a folder", panel?.canChooseDirectories == true && panel?.canChooseFiles == false)
        if let panel { window.endSheet(panel, returnCode: .cancel) }
        await until(3) { window.attachedSheet == nil }
        check("phone: Cancel adds nothing", window.attachedSheet == nil && PhoneBridge.read().folders.count == 2)
        let notes = mac.file("notes")
        try? FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        phone.change { PhoneBridge.add(notes) }
        await until(5) { phone.state?.folders.count == 3 }
        check("phone: the folder added shows at the end", await shows("~/notes", in: window) && phone.state?.folders.last?.name == "~/notes")

        _ = await click(name, in: window)
        await until(15) { phone.turning == nil && phone.state?.isOn == false }
        await pause(0.5)
        let gone = await control("Add Folder…") == nil
        check("phone: one click turns it off, and the code and the folders go", gone && !mac.hasAgent && mac.servesOnlyTheOther && scanned(window) == nil)
        mac.wantsYes = true
        _ = await click(name, in: window)
        await until(5) { phone.answer != nil }
        check("phone: when Tailscale wants a yes first, its page is one click away", await control("Open Tailscale's Page…") != nil && !PhoneBridge.isOn)
    }
}
