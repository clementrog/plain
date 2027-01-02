import AppKit
import PlainKit

/// `Plain --check-themes`: each theme file in the app, what a broken one says, a theme with one side only, and
/// that Plain's own colours are still those written here. No window. Yours are in ThemeChecks+Own.swift.
enum ThemeChecks {
    private static var passed = 0
    private static var failures: [String] = []

    static func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if ok {
            passed += 1
            print("PASS  \(name)")
        } else {
            failures.append(name)
            print("FAIL  \(name)  -- \(detail())")
        }
    }

    static func run(_ arguments: [String]) -> Int32 {
        if arguments.first == "--kept", arguments.count == 2, let defaults = UserDefaults(suiteName: arguments[1]) {
            // For the window self-test: what a launch takes from these settings.
            return MainActor.assumeIsolated {
                _ = NSApplication.shared
                Looks.restore(from: defaults)
                let page = String(format: "%08X", drawn(Theme.page, dark: NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua))
                Fonts.restore(from: defaults)
                print("KEPT: \(Looks.theme) \(Looks.appearance.rawValue) \(page.prefix(6)) \(Theme.face.name)")
                return 0
            }
        }
        // Yours are then in a temp folder.
        Checks.running = true
        files()
        broken()
        own()
        oneSide()
        plain()
        print("THEMES: \(passed) passed, \(failures.count) failed")
        return failures.isEmpty ? 0 : 1
    }

    // MARK: The files

    private static func files() {
        let files = ((try? FileManager.default.contentsOfDirectory(at: Looks.folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "plaintheme" }
        for file in files {
            do {
                let theme = try ThemeFile(Data(contentsOf: file))
                for (word, side) in [("light", theme.light), ("dark", theme.dark)] {
                    guard let side else { continue }
                    let low = contrasts(side).filter { $0.ratio < 4.5 }
                    check("\(theme.name), \(word): every word reads at 4.5 or more", low.isEmpty,
                          low.map { "\($0.what) \(String(format: "%.2f", $0.ratio))" }.joined(separator: ", "))
                }
            } catch {
                check(file.lastPathComponent, false, "\(error)")
            }
        }
        let names = ThemeFile.all(in: Looks.folder).map(\.theme.name)
        check("the list: Clément's two, then the makers'", Array(names.prefix(6)) == ["Graphite", "Mineral", "Catppuccin", "Tokyo Night", "Gruvbox", "Rosé Pine"]
              && names.count == files.count, "\(names) of \(files.count) files")
    }

    /// Each colour that carries words, on what it is drawn on.
    private static func contrasts(_ side: ThemeFile.Side) -> [(what: String, ratio: Double)] {
        let page = side.page, panel = side.panel
        func on(_ under: ThemeFile.Color, _ tints: ThemeFile.Color...) -> ThemeFile.Color { tints.reduce(under) { $1.on($0) } }
        return [
            ("text", side.text.contrast(with: page)), ("muted", side.muted.contrast(with: page)),
            ("accent, and the page's colour on it", side.accent.contrast(with: page)), ("removed", side.removed.contrast(with: page)),
            ("added as a sign", side.addedSign.contrast(with: page)), ("note as words", side.noteSign.contrast(with: page)),
            ("text on a note", side.text.contrast(with: on(page, side.noteTint))),
            ("text on new words", side.text.contrast(with: on(page, side.addedTint))),
            ("text on new words in the changes panel", side.text.contrast(with: on(page, side.addedRow, side.addedWords))),
            ("text on old words in the changes panel", side.text.contrast(with: on(page, side.removedRow, side.removedWords))),
            ("text on a panel", side.text.contrast(with: panel)), ("muted on a panel", side.muted.contrast(with: panel)),
            ("yours in a conflict", side.text.contrast(with: on(panel, side.noteTint))),
            ("theirs in a conflict", side.text.contrast(with: on(panel, side.accentTint))),
        ]
    }

    // MARK: Files that are wrong, or hold little

    static func read(_ text: String) -> Swift.Result<ThemeFile, Error> {
        Swift.Result { try ThemeFile(Data(text.utf8)) }
    }

    private static func broken() {
        let dark = ##""dark": {"page": "#1A1B26", "text": "#C0CAF5", "accent": "#7AA2F7"}"##
        let cases: [(String, String)] = [
            (##"{"name": "A", "dark": {"page": "#1A1B26", "accent": "#7AA2F7"}}"##, "Its dark side has no text color."),
            (##"{"name": "A", "light": {"page": "white", "text": "#000000", "accent": "#0000FF"}}"##, "Its light side has a page color that is not like #1A2B3C: white"),
            (##"{"name": "A", "light": {"page": "#FFF", "text": "#000000", "accent": "#0000FF"}}"##, "Its light side has a page color that is not like #1A2B3C: #FFF"),
            (##"{"name": "A", "light": {"page": "#FFFFFF", "text": "#000000", "accent": "#0000FF", "note": 7}}"##, "Its light side has a note color that is not like #1A2B3C: 7"),
            (##"{"name": "A", "light": "#FFFFFF"}"##, "Its light side is not one { … } of colors."),
            (##"{"name": "A"}"##, "It has no light and no dark colors."),
            ("{\(dark)}", "The theme has no name."),
            ("[1, 2]", "The file is not one { … } of names and values."),
        ]
        for (text, sentence) in cases {
            var said = "nothing: it was read"
            if case .failure(let error) = read(text) { said = "\(error)" }
            check("a broken file says: \(sentence)", said == sentence, said)
        }
        for text in ["", "{\"name\": \"A\",, }", "\u{0}\u{1}"] {
            var said = "nothing: it was read"
            if case .failure(let error) = read(text) { said = "\(error)" }
            check("what is not JSON is said to be so: \(text.debugDescription)", said.hasPrefix("The file is not JSON"), said)
        }
        let more = read("{\"name\": \"A\", \"version\": 3, \(dark.dropLast()), \"glow\": \"red\"}}")
        check("keys that are not known are left alone", (try? more.get())?.dark?.page.hex == "#1A1B26", "\(more)")
        // Three colours are enough: the rest is mixed from them, or Plain's.
        if let side = (try? read("{\"name\": \"A\", \(dark)}").get())?.dark {
            let low = contrasts(side).filter { $0.ratio < 4.5 }
            check("three colours make a whole theme", low.isEmpty && side.note.hex == "#FABF38" && side.added.hex == "#3FB950", "\(low)")
        } else {
            check("three colours make a whole theme", false, "not read")
        }
        // Colours too close to read are moved, toward white on a dark page and black on a light one.
        let faint = try? read(##"{"name": "A", "light": {"page": "#FFFFFF", "text": "#DDDDDD", "accent": "#FFEE00"}, "dark": {"page": "#000000", "text": "#222222", "accent": "#000044"}}"##).get()
        for (word, side) in [("light", faint?.light), ("dark", faint?.dark)] {
            let low = side.map { contrasts($0).filter { $0.ratio < 4.5 } }
            check("faint words are moved until they read, \(word)", low?.isEmpty == true, "\(String(describing: low))")
        }
    }

    // MARK: What is drawn

    /// A colour as it is drawn in light or dark: 0xRRGGBBAA.
    private static func drawn(_ color: NSColor, dark: Bool) -> UInt32 {
        var value: UInt32 = 0
        NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            guard let c = color.usingColorSpace(.sRGB) else { return }
            for part in [c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent] {
                value = value << 8 | UInt32((min(max(part, 0), 1) * 255).rounded())
            }
        }
        return value
    }

    private static func oneSide() {
        let theme = try? read(##"{"name": "Night", "dark": {"page": "#101010", "text": "#F0F0F0", "accent": "#80C0FF"}}"##).get()
        PlainEditorView.theme = theme
        defer { PlainEditorView.theme = nil }
        check("a theme for dark only: dark is the theme's", theme != nil && drawn(Theme.page, dark: true) == 0x101010FF
              && drawn(Theme.text, dark: true) == 0xF0F0F0FF && drawn(Theme.link, dark: true) == 0x80C0FFFF)
        check("and light is Plain's own", differences(dark: false).isEmpty, differences(dark: false).joined(separator: ", "))
    }

    private static func plain() {
        for dark in [false, true] {
            let wrong = differences(dark: dark)
            check("Plain's own colours are those of before, \(dark ? "dark" : "light")", wrong.isEmpty, wrong.joined(separator: ", "))
        }
        PlainEditorView.theme = ThemeFile.all(in: Looks.folder).first?.theme
        check("a theme changes them", !differences(dark: false).isEmpty && !differences(dark: true).isEmpty)
        Theme.inPane = true
        let inPane = [Theme.page, Theme.text, Theme.secondary, Theme.dim, Theme.link].map { drawn($0, dark: true) }
        Theme.inPane = false
        check("but not in a terminal's pane", inPane == [NSColor.textBackgroundColor, .textColor, .secondaryLabelColor, .tertiaryLabelColor, .linkColor]
            .map { drawn($0, dark: true) }, "\(inPane)")
        PlainEditorView.theme = nil
        check("and Plain again gives them back", differences(dark: false).isEmpty && differences(dark: true).isEmpty)
    }

    /// Plain's own colours that are not what they were before there were themes: the system's by their own
    /// names, the others as they were written.
    private static func differences(dark: Bool) -> [String] {
        let system: [(String, NSColor, NSColor)] = [
            ("page", Theme.page, .textBackgroundColor), ("text", Theme.text, .textColor), ("label", Theme.label, .labelColor),
            ("secondary", Theme.secondary, .secondaryLabelColor), ("dim", Theme.dim, .tertiaryLabelColor), ("link", Theme.link, .linkColor),
            ("line", Theme.line, .separatorColor), ("codeBackground", Theme.codeBackground, .quaternaryLabelColor),
            ("codeBlockBackground", Theme.codeBlockBackground, .quinaryLabel), ("boxFill", Theme.boxFill, .controlAccentColor),
            ("tick", Theme.tick, .white),
        ]
        let written: [(String, NSColor, UInt32, UInt32)] = [
            ("noteMark", Theme.noteMark, 0xF5AD1A80, 0xFAC2478C),
            ("noteMarkLit", Theme.noteMarkLit, 0xF5A30DE6, 0xFFC74CF2),
            ("noteTint", Theme.noteTint, 0xFABD2933, 0xFAC2472B),
            ("noteLine", Theme.noteLine, 0xE3A33BE6, 0xF0B554D9),
            ("noteMarkLines", Theme.noteMarkLines, 0xFFFFFFD9, 0x1A1A1A8C),
            ("changeBar", Theme.changeBar, 0x2DA44EFF, 0x3FB950FF),
            ("removedMark", Theme.removedMark, 0xD1242FFF, 0xEF5B5BFF),
            ("focusFill", Theme.focusFill, 0x2DA44E29, 0x3FB95038),
            ("addedUnderline", Theme.addedUnderline, 0x2DA44EB3, 0x3FB95099),
            ("quietBar", Theme.quietBar, 0x2DA44E80, 0x3FB95073),
            ("removedFill", Theme.removedFill, 0xD1242F1A, 0xEF5B5B24),
            ("removedText", Theme.removedText, 0xC2353FFF, 0xEF8A8AFF),
            ("conflictBar", Theme.conflictBar, 0xD68A1EFF, 0xE5A445FF),
            ("conflictUnderline", Theme.conflictUnderline, 0xD68A1EE6, 0xE5A445CC),
            ("conflictBoxFill", Theme.conflictBoxFill, 0xFFFFFFFF, 0x26272BFF),
            ("conflictBoxEdge", Theme.conflictBoxEdge, 0x0000001A, 0xFFFFFF1A),
            ("conflictDim", Theme.conflictDim, 0x86868BFF, 0x8D8E93FF),
            ("conflictStrong", Theme.conflictStrong, 0x1D1D1FFF, 0xF2F2F4FF),
            ("conflictMineFill", Theme.conflictMineFill, 0xD68A1E2E, 0xE5A44538),
            ("conflictTheirsFill", Theme.conflictTheirsFill, 0x2F6BDE24, 0x6FA8F738),
            ("conflictDivider", Theme.conflictDivider, 0x00000014, 0xFFFFFF14),
            ("conflictChoice", Theme.conflictChoice, 0x2F6BDEFF, 0x3166C9FF),
            ("conflictIdleChoice", Theme.conflictIdleChoice, 0x0000000D, 0xFFFFFF0F),
            ("conflictChoiceText", Theme.conflictChoiceText, 0x1D1D1FFF, 0xE8E8EAFF),
        ]
        func near(_ a: UInt32, _ b: UInt32) -> Bool {
            stride(from: 0, to: 32, by: 8).allSatisfy { abs(Int(a >> $0 & 0xFF) - Int(b >> $0 & 0xFF)) <= 1 }
        }
        func said(_ name: String, _ is: UInt32, _ was: UInt32) -> String { String(format: "%@ %08X, was %08X", name, `is`, was) }
        return system.compactMap { name, color, before in
            let (now, was) = (drawn(color, dark: dark), drawn(before, dark: dark))
            return now == was ? nil : said(name, now, was)
        } + written.compactMap { name, color, light, night in
            let (now, was) = (drawn(color, dark: dark), dark ? night : light)
            return near(now, was) ? nil : said(name, now, was)
        }
    }
}
