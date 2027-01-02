import AppKit
import PlainKit

/// `Plain --tour <folder> <elements.md> yours`: the windows that make a theme, add one and change one of yours, light
/// and dark, and with long names. The themes are made up, in a temp folder.
extension Tour {
    /// A theme file with these names. Its colours are those of the drawings.
    static func made(_ name: String, by author: String? = nil, font: String? = nil, dark: Bool = true) -> Data {
        var top: [String: Any] = ["name": name, "light": [
            "page": "#F4F7F8", "panel": "#E6EDF0", "text": "#16323E", "muted": "#526A75", "accent": "#0B6E8A",
            "note": "#F2B84B", "added": "#2E9E6B", "removed": "#C8413B",
        ]]
        if dark {
            top["dark"] = ["page": "#0F2129", "panel": "#182E38", "text": "#DCE9EE", "muted": "#93AAB4", "accent": "#6CC5DD",
                           "note": "#F2B84B", "added": "#3FB984", "removed": "#E87A72"]
        }
        top["author"] = author
        top["font"] = font
        return ThemeFile.data(of: top)
    }

    func yours() async {
        let seaside = Self.made("Seaside", by: "Ada Marin", font: "System Serif")
        let long = Self.made("A rather long name for a theme, in forty", by: "Somebody with a long name and a studio with one that is long", font: "Georgia", dark: false)
        defer {
            SettingsWindow.shown?.window.close()
            Looks.choose(theme: "")
            Looks.choose(.automatic)
        }
        if let document = await driver.open(driver.write("tour/seaside.md", "# A page behind\n\nOne.\n")) { await front(document) }
        Looks.choose(.light)
        func both(_ slug: String, _ what: String) async {
            for appearance in [Looks.Appearance.light, .dark] {
                Looks.choose(appearance)
                await driver.pause(0.6)
                shoot("\(slug)-\(appearance.rawValue)", "\(what), \(appearance.rawValue)")
            }
            Looks.choose(.light)
            await driver.pause(0.3)
        }
        func add(_ data: Data, _ name: String) { _ = ThemeAdding.takes(driver.write("tour/\(name).plaintheme", Array(data))) }
        func dialog(_ slug: String, _ what: String, press key: SelfTest.Named) async {
            await driver.until(3) { ThemeDialog.shown.first?.window.isVisible == true }
            guard ThemeDialog.shown.first != nil else { return miss(slug, "no dialog") }
            await both(slug, what)
            await driver.press(key)
            await driver.until(3) { ThemeDialog.shown.isEmpty }
        }

        add(seaside, "seaside")
        await dialog("add", "Add the theme Seaside?", press: .returnKey)
        add(seaside, "again")
        await dialog("replace", "Replace your theme Seaside?", press: .escape)
        add(long, "long")
        await dialog("add-long", "A long name, a long maker, and only light colors", press: .escape)
        add(Data(##"{"name": "Seaside", "light": {"page": "#FFFFFF", "text": "#000000", "accent": "#0000FF"}, "dark": {"page": "#000000"}}"##.utf8), "broken")
        await dialog("problem", "A theme with a problem", press: .returnKey)
        add(Data("not a theme".utf8), "no-json")
        await dialog("problem-no-name", "A file that is no theme", press: .returnKey)

        SettingsWindow.show()
        guard let settings = SettingsWindow.shown?.window else { return miss("settings", "no window") }
        SettingsWindow.shown?.selectedTabViewItemIndex = 0
        var panel: NSWindow? { settings.childWindows?.first { $0.isVisible } }
        func open(_ button: String) async -> Bool {
            _ = await driver.click(button, in: settings)
            await driver.until(3) { panel != nil }
            return panel != nil
        }
        await both("settings", "Settings > General with Seaside on")
        if await open("Theme") { await both("tiles", "The Theme row open") } else { miss("tiles", "no tiles") }
        await driver.press(.escape)
        await driver.until(2) { panel == nil }
        if await open("More for Seaside") { await both("more", "What … holds") } else { miss("more", "no menu") }
        if let panel, await driver.click("Share…", in: panel) {
            await driver.pause(1.5)
            shoot("share", "Share…, the Mac's own menu")
            await driver.press(.escape)
        } else { miss("share", "no Share…") }

        // Many themes: the tiles scroll.
        for number in 1...20 {
            let data = Self.made("Number \(number)", dark: number % 2 == 0)
            _ = try? Looks.own.save(data, named: "Number \(number)")
        }
        _ = try? Looks.own.save(long, named: "A rather long name")
        Looks.readOwn()
        if let id = Looks.themes.first(where: { $0.name.hasPrefix("A rather") })?.id { Looks.choose(theme: id) }
        SettingsWindow.lookChanged()
        await both("settings-long", "Settings > General with a long name on")
        if await open("Theme") { await both("tiles-many", "Many themes of yours") } else { miss("tiles-many", "no tiles") }
        await driver.press(.escape)
        await driver.until(2) { panel == nil }
        if let more = await driver.elements(in: settings).first(where: { $0.name.hasPrefix("More for") })?.name, await open(more) {
            await both("more-long", "What … holds, a long name")
        } else { miss("more-long", "no menu") }
        await driver.press(.escape)
        settings.close()

        if let id = Looks.themes.first(where: { $0.name == "Seaside" })?.id { Looks.choose(theme: id) }
        ThemeEditor.show()
        guard let new = ThemeEditor.open.first else { return miss("new", "no window") }
        await driver.until(2) { new.window.isKeyWindow }
        await both("new", "New Theme…, as it opens")
        await driver.type("Sea wall")
        await both("new-named", "New Theme… with a name")
        _ = await driver.click("Font", in: new.window)
        await driver.until(3) { new.window.childWindows?.contains { $0.isVisible } == true && !FontFamilies.shared.all.isEmpty }
        await both("new-fonts", "New Theme…, the fonts")
        await driver.press(.escape)
        await driver.pause(0.4)
        if let well = await driver.elements(in: new.window).first(where: { $0.role == "AXColorWell" }) {
            await driver.click(at: well.center, in: new.window)
            await driver.pause(1.2)
            shoot("new-well", "New Theme…, a color well open")
        } else { miss("new-well", "no color well") }
        await driver.press("w", [.command])
        new.window.close()
        ThemeEditor.show()
        if let blank = ThemeEditor.open.first {
            blank.draft.name = "A rather long name for a theme, in forty"
            blank.draft.author = "Somebody with a long name and a studio with one that is long"
            blank.draft.font = "A Font This Mac Does Not Have Anywhere"
            await both("new-long", "New Theme…, long names")
            blank.window.close()
        }
        Looks.choose(theme: "")
        ThemeEditor.show()
        if let plain = ThemeEditor.open.first {
            plain.draft.name = "From Plain"
            await both("new-plain", "New Theme…, from Plain's own colors")
            plain.window.close()
        }
    }
}
