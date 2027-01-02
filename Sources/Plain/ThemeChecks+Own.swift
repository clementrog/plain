import AppKit
import PlainKit

/// The part of `--check-themes` on the themes someone makes, adds and shares: the limits of a file, the link, the
/// folder they are kept in, names that are taken, and the font of a theme. In a temp folder.
extension ThemeChecks {
    static func own() {
        limits()
        written()
        links()
        kept()
        MainActor.assumeIsolated { drafts() }
        fonts()
        claims()
    }

    private static let dark = ##""dark": {"page": "#1A1B26", "text": "#C0CAF5", "accent": "#7AA2F7"}"##

    private static func file(_ name: String, _ more: String = "") -> Data { Data("{\"name\": \"\(name)\", \(more)\(dark)}".utf8) }

    private static func said(_ data: Data) -> String {
        do { return "read: \(try ThemeFile(data).name)" } catch { return "\(error)" }
    }

    private static func limits() {
        func long(_ count: Int) -> String { String(repeating: "é", count: count) }
        let cases: [(String, Data, String)] = [
            ("a name of 40 characters", file(long(40)), "read: \(long(40))"),
            ("a longer one", file(long(41)), "The name is longer than 40 characters."),
            ("a longer maker", file("A", "\"author\": \"\(long(61))\", "), "The author is longer than 60 characters."),
            ("a longer line about it", file("A", "\"about\": \"\(long(81))\", "), "The about is longer than 80 characters."),
            ("a name on two lines", file("A\\nB"), "The name is not one plain line of text."),
            ("a control character", file("A", "\"author\": \"A\\u0007\", "), "The author is not one plain line of text."),
            ("what turns the writing around", file("A", "\"author\": \"a\\u202eb\", "), "The author is not one plain line of text."),
            ("an emoji that holds a joiner", file("👩‍🚀"), "read: 👩‍🚀"),
            ("room around a name", file("  Seaside "), "read: Seaside"),
            ("64 KB", file("A", "\"more\": \"\(String(repeating: "x", count: 64 * 1024 - file("A", "\"more\": \"\", ").count))\", "), "read: A"),
            ("one byte over 64 KB", file("A", "\"more\": \"\(String(repeating: "x", count: 64 * 1024 + 1 - file("A", "\"more\": \"\", ").count))\", "),
             "The file is larger than 64 KB."),
        ]
        for (what, data, sentence) in cases { check("limits: \(what)", said(data) == sentence, String(said(data).prefix(200))) }
        for (link, counts) in [("https://example.com/me", true), ("HTTP://example.com", true), ("javascript:alert(1)", false), ("file:///etc/hosts", false)] {
            let read = try? ThemeFile(file("A", "\"link\": \"\(link)\", "))
            check("limits: a link counts on the web only: \(link)", read != nil && (read?.link != nil) == counts, "\(read?.link ?? "none")")
        }
        let long200 = said(Data("{\"name\": \"A\", \"dark\": {\"page\": \"\(long(200))\\n\"}}".utf8))
        check("limits: a wrong color is said in short", long200 == "Its dark side has a page color that is not like #1A2B3C: \(long(20))…", long200)
        var name: String?
        do { _ = try ThemeFile(Data(##"{"name": "Seaside", "dark": {"page": "#1A1B26"}}"##.utf8)) } catch { name = (error as? ThemeFile.Problem)?.theme }
        check("limits: a problem has the theme's name", name == "Seaside", "\(name ?? "none")")
        let all = try? ThemeFile(file("A", ##""font": "Georgia", "about": "Cool, like [deep water].", "##))
        check("a font and a line about it are read", all?.font == "Georgia" && all?.about == "Cool, like [deep water].", "\(String(describing: all))")
    }

    private static func written() {
        let shipped = (try? FileManager.default.contentsOfDirectory(at: Looks.folder, includingPropertiesForKeys: nil)) ?? []
        for file in shipped where file.pathExtension == "plaintheme" {
            guard let data = try? Data(contentsOf: file), let top = try? ThemeFile.top(of: data) else { continue }
            check("\(file.lastPathComponent), read and written, is the same file", ThemeFile.data(of: top) == data)
        }
        let odd = Data(##"{"zeta": [1, {"b": null, "a": 0.5}], "name": "A/B \"é\"", "dark": {"glow": "red", "text": "#C0CAF5", "page": "#1A1B26", "accent": "#7AA2F7"}}"##.utf8)
        let again = (try? ThemeFile.top(of: odd)).map { String(decoding: ThemeFile.data(of: $0), as: UTF8.self) }
        check("keys that are not known are written last, as they were", again == ##"""
            {
              "name": "A/B \"é\"",
              "dark": {
                "page": "#1A1B26",
                "text": "#C0CAF5",
                "accent": "#7AA2F7",
                "glow": "red"
              },
              "zeta": [1,{"a":0.5,"b":null}]
            }

            """##, again ?? "not read")
    }

    private static func links() {
        for data in [file("A"), file("Crème ~ü>?"), Data([0xFB, 0xFF, 0xFE]), Data([0xFB, 0xFF]), Data([0xFB])] {
            let link = ThemeFile.link(to: data)
            check("a link holds the file, \(data.count) bytes", link.flatMap(ThemeFile.data(in:)) == data
                  && link?.absoluteString.dropFirst("plainmac://theme?file=".count).allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) } == true,
                  link?.absoluteString ?? "none")
        }
        // As scripts/themes-page.py of the website writes one.
        let site = "plainmac://theme?file=eyJuYW1lIjogIkNyw6htZSB-w7w-PyIsICJkYXJrIjogeyJwYWdlIjogIiMxQTFCMjYiLCAidGV4dCI6ICIjQzBDQUY1IiwgImFjY2VudCI6ICIjN0FBMkY3In19"
        check("a link of the website is read", URL(string: site).flatMap(ThemeFile.data(in:)).map(said) == "read: Crème ~ü>?")
        let others = ["plainmac://theme", "plainmac://theme?url=https://e.com/a.plaintheme", "plainmac://open?file=e30", "plainmac:theme?file=e30", "https://theme?file=e30"]
        check("any other link is not one", others.allSatisfy { URL(string: $0).flatMap(ThemeFile.data(in:)) == nil })
        let cut = URL(string: String(site.dropLast(9))).flatMap(ThemeFile.data(in:)).map(said) ?? "nothing"
        let wrong = URL(string: "plainmac://theme?file=!!").flatMap(ThemeFile.data(in:)).map(said) ?? "nothing"
        check("a link that is cut says so", cut.hasPrefix("The file is not JSON") && wrong.hasPrefix("The file is not JSON"), "\(cut) \(wrong)")
    }

    private static func kept() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("plain-themes-\(UUID().uuidString.prefix(8))")
        let discard = OwnThemes.discard
        OwnThemes.discard = { try FileManager.default.removeItem(at: $0) }
        defer {
            OwnThemes.discard = discard
            try? FileManager.default.removeItem(at: folder)
        }
        let themes = OwnThemes(folder: folder, taken: ["Plain"] + ThemeFile.all(in: Looks.folder).map(\.theme.name))
        func files() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
        func names() -> [String] { themes.all.map(\.theme.name) }
        do {
            let seaside = file("Seaside", "\"glow\": 7, "), first = try themes.arrival(seaside)
            check("yours: nothing is kept before it is added", first.replaces == nil && files().isEmpty && themes.all.isEmpty)
            let id = try themes.add(first)
            check("yours: a theme is kept as it came", OwnThemes.holds(id) && files() == ["Seaside.plaintheme"] && (try? Data(contentsOf: themes.url(of: id))) == seaside, "\(id) \(files())")
            check("yours: none of the app's is taken for one", !ThemeFile.all(in: Looks.folder).contains { OwnThemes.holds($0.id) } && !OwnThemes.holds(""))
            let second = try themes.arrival(file("seaside", "\"author\": \"Ada\", "))
            check("yours: a name you have replaces that one", second.replaces == id, "\(second.replaces ?? "none")")
            let same = try themes.add(second)
            check("yours: in its file", same == id && files() == ["Seaside.plaintheme"] && themes.all.first?.theme.author == "Ada", "\(files())")

            let mineral = try themes.arrival(file("mineral", "\"glow\": 7, "))
            check("yours: the name of a theme in the app gets a 2", mineral.theme.name == "mineral 2" && mineral.replaces == nil, mineral.theme.name)
            let two = try themes.add(mineral)
            check("yours: and keeps the rest of its file", (try? ThemeFile.top(of: Data(contentsOf: themes.url(of: two))))?["glow"] as? Int == 7)
            check("yours: added again, it replaces the one with the 2", try themes.arrival(file("Mineral")).replaces == two)
            check("yours: so does Plain's own name", try themes.arrival(file("Plain")).theme.name == "Plain 2")

            let odd = try themes.add(themes.arrival(file("../a:b"))), hidden = try themes.add(themes.arrival(file(".")))
            check("yours: a name is never a path or a hidden file", files().contains("-a-b.plaintheme") && files().contains("Theme.plaintheme") && themes.all.contains { $0.id == odd }
                  && themes.all.contains { $0.id == hidden }, "\(files())")

            check("yours: a free name stays", themes.free("Moss") == "Moss" && themes.free("Seaside", for: id) == "Seaside")
            check("yours: a taken one gets the next number", themes.free("SEASIDE") == "SEASIDE 2" && themes.free("Mineral") == "Mineral 3", "\(themes.free("SEASIDE")) \(themes.free("Mineral"))")
            let long = String(repeating: "n", count: 40)
            _ = try themes.add(themes.arrival(file(long)))
            check("yours: within 40 characters", themes.free(long) == String(repeating: "n", count: 38) + " 2", themes.free(long))

            // Another file is there under the name this one would have.
            try Data("not a theme".utf8).write(to: folder.appendingPathComponent("Moss.plaintheme"))
            let moss = try themes.save(file("Moss"), named: "Moss", over: id)
            check("yours: with another name it gets another file, and writes over none",
                  files().contains("Moss 2.plaintheme") && !files().contains("Seaside.plaintheme") && names().contains("Moss") && !names().contains("seaside")
                    && (try? String(contentsOf: folder.appendingPathComponent("Moss.plaintheme"), encoding: .utf8)) == "not a theme", "\(files())")
            try themes.delete(moss)
            check("yours: deleted, it is gone", !names().contains("Moss") && !files().contains("Moss 2.plaintheme"), "\(files())")
        } catch {
            check("yours: the folder is written and read", false, "\(error)")
        }
    }

    /// What the window of New Theme… and Edit… writes.
    @MainActor private static func drafts() {
        guard Looks.ownFolder.path.hasPrefix(FileManager.default.temporaryDirectory.path) else { return check("editor: in a temp folder", false, Looks.ownFolder.path) }
        do {
            for from in [""] + ThemeFile.all(in: Looks.folder).map(\.id) {
                let draft = ThemeDraft(from: from), read = try ThemeFile(draft.data(named: "New"))
                check("editor: a new theme from \(from.isEmpty ? "Plain" : from) reads back as the window shows it", read.name == "New" && read.font == nil && read.author == nil && read.link == nil
                      && read.light == draft.side(dark: false) && read.dark == draft.side(dark: true), "\(read)")
            }
            let new = ThemeDraft(from: "")
            new.set("accent", dark: true, to: ThemeFile.Color("#FFD166")!)
            (new.author, new.font) = ("  Ada ", "System Serif")
            let made = try ThemeFile(new.data(named: "New"))
            check("editor: a color, the maker and the font are in the file", made.author == "Ada" && made.font == "System Serif" && made.dark?.accent.hex == "#FFD166", "\(made)")

            // One side, a key Plain does not know, a color too pale to read, and none for what is added.
            let given = ##"{"name": "Given", "glow": 7, "link": "https://e.com", "light": {"page": "#FFFFFF", "text": "#111111", "accent": "#88BBFF", "shine": "x"}}"##
            let id = try Looks.own.save(Data(given.utf8), named: "Given"), untouched = try ThemeDraft(editing: id)
            let before = try ThemeFile.top(of: Data(given.utf8)) as NSDictionary
            check("editor: saved with nothing changed, a file says the same", try ThemeFile.top(of: untouched.data(named: "Given")) as NSDictionary == before)
            check("editor: a color is shown as the file has it, and drawn so it can be read", untouched.color("accent", dark: false).hex == "#88BBFF" && untouched.side(dark: false).accent.hex != "#88BBFF")
            let edit = try ThemeDraft(editing: id)
            edit.set("text", dark: false, to: ThemeFile.Color("#222222")!)
            let light = try ThemeFile.top(of: edit.data(named: "Given"))
            check("editor: one color changed is the only change", light["dark"] == nil && light["glow"] as? Int == 7
                  && light["light"] as? [String: String] == ["page": "#FFFFFF", "text": "#222222", "accent": "#88BBFF", "shine": "x"], "\(light)")
            edit.set("page", dark: true, to: ThemeFile.Color("#101010")!)
            let both = try ThemeFile(edit.data(named: "Given"))
            check("editor: a side it did not have is written whole once it is changed", both.dark == edit.side(dark: true) && both.dark?.page.hex == "#101010", "\(both)")
            try FileManager.default.removeItem(at: Looks.ownFolder)
        } catch {
            check("editor: its files are read", false, "\(error)")
        }
    }

    /// The built app opens the files and the links. The one the checks run on must not: this Mac's would open in it.
    private static func claims() {
        guard let info = Bundle.main.infoDictionary, let id = Bundle.main.bundleIdentifier else { return }
        let links = info["CFBundleURLTypes"] != nil, type = info["UTExportedTypeDeclarations"] != nil
        let opens = (info["CFBundleDocumentTypes"] as? [[String: Any]] ?? []).contains { ($0["LSItemContentTypes"] as? [String])?.contains("com.clementrog.plain.theme") == true }
        let isOwner = id == "com.clementrog.plain"
        check("type: \(id) \(isOwner ? "has the theme files and the links" : "claims no theme file and no link")", [links, type, opens] == Array(repeating: isOwner, count: 3), "\(links) \(type) \(opens)")
    }

    private static func fonts() {
        var font = FontChoice(yours: "Georgia")
        check("font: yours without a theme's", font.shown == "Georgia")
        font.pick(themeWith: "Menlo")
        check("font: a theme's shows, and yours is kept", font.shown == "Menlo" && font.yours == "Georgia")
        font.pick(themeWith: nil)
        check("font: a theme without one, or with one this device does not have, brings yours back", font.shown == "Georgia")
        font.pick(themeWith: "Menlo")
        font.pick("Times")
        check("font: one picked while the theme is on wins", font.shown == "Times" && font.yours == "Times")
        check("font: also after a launch", FontChoice(yours: font.yours, theme: "Menlo", yoursWins: font.yoursWins).shown == "Times")
        font.pick(themeWith: "Menlo")
        check("font: until a theme is picked", font.shown == "Menlo" && font.yours == "Times")
    }
}
