import Foundation

/// A colour theme: one `.plaintheme` file, read here for the Mac and the iPhone. The file is JSON, with a
/// `name`, an `author`, a `link`, a `font` and an `about` when it has them, and the colours of `light`, of `dark`,
/// or of both. Each needs `page`, `text` and `accent`, and may give `panel`, `muted`, `note`, `added` and `removed`.
/// Plain's own look has no file: it is what is drawn when there is no theme, or for a side a theme leaves out.
/// A file may come from a stranger: it is small, its words are short and on one line, and nothing in it is run,
/// fetched or shown as markup.
package struct ThemeFile: Equatable {
    package let name: String
    package let author: String?
    /// The maker's page. Only one on the web counts.
    package let link: String?
    /// The font of the text, by its name in the Font menu: "System Serif", "Georgia". See `FontChoice`.
    package let font: String?
    /// One line by the maker, for plainmac.com/themes only.
    package let about: String?
    package let light: Side?
    package let dark: Side?

    /// A colour in sRGB, from 0 to 1, and how much of it covers what is under it.
    package struct Color: Equatable {
        package let red, green, blue: Double
        package var alpha = 1.0

        package init(_ red: Double, _ green: Double, _ blue: Double) {
            (self.red, self.green, self.blue) = (red, green, blue)
        }

        /// `#RRGGBB`, nothing else.
        package init?(_ text: String) {
            guard text.utf8.count == 7, text.first == "#", text.dropFirst().allSatisfy(\.isHexDigit),
                  let value = Int(text.dropFirst(), radix: 16) else { return nil }
            self.init(Double(value >> 16) / 255, Double(value >> 8 & 0xFF) / 255, Double(value & 0xFF) / 255)
        }

        package static let black = Color(0, 0, 0), white = Color(1, 1, 1)

        package var hex: String {
            String(format: "#%02X%02X%02X", Int((red * 255).rounded()), Int((green * 255).rounded()), Int((blue * 255).rounded()))
        }

        /// This colour as a tint: what is under it shows through.
        package func at(_ alpha: Double) -> Color {
            var tint = self
            tint.alpha = alpha
            return tint
        }

        /// This tint laid on an opaque colour.
        package func on(_ under: Color) -> Color {
            func mix(_ over: Double, _ under: Double) -> Double { under + (over - under) * alpha }
            return Color(mix(red, under.red), mix(green, under.green), mix(blue, under.blue))
        }

        /// How light it is, from 0 to 1, as WCAG counts it.
        package var luminance: Double {
            func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }

        /// The contrast of two opaque colours, 1 to 21, as WCAG counts it. Words need 4.5.
        package func contrast(with other: Color) -> Double {
            let (a, b) = (luminance, other.luminance)
            return (max(a, b) + 0.05) / (min(a, b) + 0.05)
        }
    }

    /// The colours of a theme in light or in dark: the eight of its file, with those that carry words made
    /// readable, and everything else Plain draws, mixed from them here and nowhere else.
    package struct Side: Equatable {
        package let page, panel, text, muted, accent, note, added, removed: Color
        /// `added` where it is a sign or a count, not a bar or a tint.
        package let addedSign: Color
        /// `note` where it is words: "1 conflict".
        package let noteSign: Color
        /// In the changes panel: a row of new lines or old ones, and on it the words that changed.
        package let addedRow, addedWords, removedRow, removedWords: Color
        /// `accent` as words on a row of Settings on the iPhone, and in a conflict's box there.
        package let rowAccent: Color
        /// The page is dark, whichever side this is.
        package let isDark: Bool
        private let removedAsGiven: Color

        package init(page: Color, panel: Color?, text: Color, muted: Color?, accent: Color, note: Color?, added: Color?, removed: Color?) {
            let isDark = page.contrast(with: .white) > page.contrast(with: .black)
            let removedAsGiven = removed ?? Color(isDark ? "#EF5B5B" : "#D1242F")!
            self.page = page
            self.isDark = isDark
            self.note = note ?? Color("#FABF38")!
            self.added = added ?? Color(isDark ? "#3FB950" : "#2DA44E")!
            self.removedAsGiven = removedAsGiven
            let panel = panel ?? text.at(isDark ? 0.07 : 0.03).on(page)
            self.panel = panel
            let accent = Self.readable(accent, on: [page])
            self.accent = accent
            let (noteTint, addedTint) = (Self.noteTint(self.note, isDark), Self.addedTint(self.added, isDark))
            self.text = Self.readable(text, on: [page, noteTint.on(page), addedTint.on(page),
                                                 panel, noteTint.on(panel), Self.accentTint(accent, isDark).on(panel)])
            self.muted = Self.readable(muted ?? text.at(0.6).on(page), on: [page, panel])
            self.removed = Self.readable(removedAsGiven, on: [page])
            addedSign = Self.readable(self.added, on: [page])
            noteSign = Self.readable(self.note, on: [page])
            rowAccent = Self.readable(accent, on: [page, panel, Self.code(self.text, isDark).on(page)])
            (addedRow, addedWords) = Self.row(addedTint, text: self.text, page: page)
            (removedRow, removedWords) = Self.row(Self.removedTint(removedAsGiven, isDark), text: self.text, page: page)
        }

        /// The words that changed are on twice the tint, or as much of it as their text allows, and their row on the
        /// tint, a step lighter than they are. They are drawn over the row, so they are given what it lacks.
        private static func row(_ tint: Color, text: Color, page: Color) -> (row: Color, words: Color) {
            var strong = tint.alpha * 2
            while strong > 0.1, text.contrast(with: tint.at(strong).on(page)) < 4.5 { strong -= 0.01 }
            let row = min(tint.alpha, strong - 0.08)
            return (tint.at(row), tint.at((strong - row) / (1 - row)))
        }

        /// A colour that carries words, moved toward black on a light page or white on a dark one until it reads
        /// on everything they are drawn on, the page first.
        private static func readable(_ color: Color, on pages: [Color]) -> Color {
            let end: Color = pages[0].contrast(with: .white) > pages[0].contrast(with: .black) ? .white : .black
            for step in 0...50 {
                let moved = end.at(Double(step) / 50).on(color)
                if pages.allSatisfy({ moved.contrast(with: $0) >= 4.5 }) { return moved }
            }
            return end
        }

        private static func noteTint(_ note: Color, _ isDark: Bool) -> Color { note.at(isDark ? 0.22 : 0.24) }
        private static func addedTint(_ added: Color, _ isDark: Bool) -> Color { added.at(isDark ? 0.20 : 0.16) }
        private static func removedTint(_ removed: Color, _ isDark: Bool) -> Color { removed.at(isDark ? 0.16 : 0.10) }

        private static func code(_ text: Color, _ isDark: Bool) -> Color { text.at(isDark ? 0.09 : 0.06) }
        private static func accentTint(_ accent: Color, _ isDark: Bool) -> Color { accent.at(isDark ? 0.20 : 0.14) }

        /// Behind the words of a note, and your side of a conflict.
        package var noteTint: Color { Self.noteTint(note, isDark) }
        /// Behind words that are new, and behind the old ones they replace.
        package var addedTint: Color { Self.addedTint(added, isDark) }
        package var removedTint: Color { Self.removedTint(removedAsGiven, isDark) }
        /// The other side of a conflict.
        package var accentTint: Color { Self.accentTint(accent, isDark) }
        /// The lines of a table, a rule, the edge of a panel.
        package var line: Color { text.at(isDark ? 0.16 : 0.12) }
        /// Behind code, in the head of a table, in the search field of ⌘K, on a pressed tab.
        package var code: Color { Self.code(text, isDark) }
        /// Under the pointer.
        package var hover: Color { text.at(isDark ? 0.06 : 0.04) }
        /// The rows of Settings on the iPhone are on the lighter of the page and the panel, as iOS has them, and
        /// the other one is behind them.
        package var rows: Color { panel.luminance > page.luminance ? panel : page }
        package var behindRows: Color { panel.luminance > page.luminance ? page : panel }
        /// A switch that is on, under its white knob: the accent, or `muted` where the knob would not show.
        package var track: Color { accent.contrast(with: .white) >= 1.5 ? accent : muted }
        /// The row of keys on top of the iPhone's keyboard, as iOS colours the keyboard from the page under it, and a key.
        package var keyboard: Color { page.at(0.5).on(Color(isDark ? "#191919" : "#C9CCD2")!) }
        package var key: Color { isDark ? Color.white.at(0.16).on(keyboard) : .white }
    }

    /// Why a file is not a theme, in one sentence for whoever wrote it, and the theme's name when it can be read.
    package struct Problem: Error, Equatable, CustomStringConvertible {
        package let description: String
        package let theme: String?
        init(_ description: String, in theme: String? = nil) { (self.description, self.theme) = (description, theme) }
    }

    package static let largest = 64 * 1024, longestName = 40, longestAuthor = 60

    /// Reads a theme. Keys that are not known are left alone.
    package init(_ data: Data) throws {
        guard data.count <= Self.largest else { throw Problem("The file is larger than 64 KB.") }
        let top = try Self.top(of: data)
        func line(_ key: String, _ most: Int) throws -> String? {
            guard let text = top[key] as? String else { return nil }
            guard text.unicodeScalars.count <= most else { throw Problem("The \(key) is longer than \(most) characters.") }
            guard text.unicodeScalars.allSatisfy(Self.isPlain) else { throw Problem("The \(key) is not one plain line of text.") }
            let words = text.trimmingCharacters(in: .whitespaces)
            return words.isEmpty ? nil : words
        }
        guard let name = try line("name", Self.longestName) else { throw Problem("The theme has no name.") }
        func side(_ key: String) throws -> Side? {
            guard let value = top[key] else { return nil }
            guard let colors = value as? [String: Any] else { throw Problem("Its \(key) side is not one { … } of colors.", in: name) }
            func color(_ role: String) throws -> Color? {
                guard let value = colors[role] else { return nil }
                guard let color = (value as? String).flatMap(Color.init) else {
                    throw Problem("Its \(key) side has a \(role) color that is not like #1A2B3C: \(Self.short(value))", in: name)
                }
                return color
            }
            func needed(_ role: String) throws -> Color {
                guard let color = try color(role) else { throw Problem("Its \(key) side has no \(role) color.", in: name) }
                return color
            }
            return Side(page: try needed("page"), panel: try color("panel"), text: try needed("text"), muted: try color("muted"),
                        accent: try needed("accent"), note: try color("note"), added: try color("added"), removed: try color("removed"))
        }
        self.name = name
        author = try line("author", Self.longestAuthor)
        link = (top["link"] as? String).flatMap(URL.init).flatMap { ["http", "https"].contains($0.scheme?.lowercased()) ? $0.absoluteString : nil }
        font = try line("font", 200)
        about = try line("about", 80)
        light = try side("light")
        dark = try side("dark")
        if light == nil, dark == nil { throw Problem("It has no light and no dark colors.", in: name) }
    }

    /// The names and values of a file, as they are written.
    package static func top(of data: Data) throws -> [String: Any] {
        let json: Any
        do { json = try JSONSerialization.jsonObject(with: data) } catch {
            let why = (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String
            throw Problem("The file is not JSON" + (why.map { ": \($0)" } ?? "."))
        }
        guard let top = json as? [String: Any] else { throw Problem("The file is not one { … } of names and values.") }
        return top
    }

    /// The file at this place, or as much of it as shows that it is too large.
    package static func data(at url: URL) throws -> Data {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        return try file.read(upToCount: largest + 1) ?? Data()
    }

    /// No line break, no control character, and none that turns the writing around. An emoji may hold its joiner.
    private static func isPlain(_ character: Unicode.Scalar) -> Bool {
        switch character.properties.generalCategory {
        case .control, .format, .surrogate, .lineSeparator, .paragraphSeparator: character == "\u{200C}" || character == "\u{200D}"
        default: true
        }
    }

    /// What was typed or pasted as a name, as a file may have it.
    package static func plain(_ typed: String, longest: Int) -> String {
        String(String.UnicodeScalarView(typed.unicodeScalars.filter(isPlain).prefix(longest)))
    }

    /// A value of a file as a sentence shows it.
    private static func short(_ value: Any) -> String {
        let text = "\(value)", start = plain(text, longest: 20)
        return start == text ? text : start + "…"
    }

    /// The file of these names and values, in the order a person reads them. Those that are not known come last.
    package static func data(of top: [String: Any]) -> Data {
        func json(_ value: Any) -> String {
            let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes])
            return data.map { String(decoding: $0, as: UTF8.self) } ?? "null"
        }
        func object(_ values: [String: Any], _ known: [String], _ margin: String) -> String {
            let keys = known.filter { values[$0] != nil } + values.keys.filter { !known.contains($0) }.sorted()
            let lines = keys.map { key in
                let value = values[key] ?? NSNull(), side = ["light", "dark"].contains(key) ? value as? [String: Any] : nil
                return "\(margin)  \(json(key)): \(side.map { object($0, roles, margin + "  ") } ?? json(value))"
            }
            return "{\n" + lines.joined(separator: ",\n") + "\n\(margin)}"
        }
        return Data((object(top, ["name", "author", "link", "font", "about", "light", "dark"], "") + "\n").utf8)
    }

    /// The eight colours of a side, by their names in the file.
    package static let roles = ["page", "panel", "text", "muted", "accent", "note", "added", "removed"]

    /// A link that holds the whole theme, so that nothing is fetched: `plainmac://theme?file=` and the file in base64url.
    package static func link(to data: Data) -> URL? {
        let text = data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        return URL(string: "plainmac://theme?file=" + text.replacingOccurrences(of: "=", with: ""))
    }

    /// The file in such a link. Nil for any other link.
    package static func data(in link: URL) -> Data? {
        guard link.scheme?.lowercased() == "plainmac", link.host()?.lowercased() == "theme",
              var text = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "file" })?.value else { return nil }
        text = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/").replacingOccurrences(of: "=", with: "")
        return Data(base64Encoded: text + String(repeating: "=", count: (4 - text.count % 4) % 4)) ?? Data()
    }

    /// The themes that come first in a list, by the names of their files. Any other comes after, by its name.
    private static let first = ["graphite", "mineral", "catppuccin", "tokyo-night", "gruvbox", "rose-pine"]

    /// The themes of a folder, in the order they are listed, each with the name of its file: `mineral` for
    /// `mineral.plaintheme`. A file that is not a theme is left out.
    package static func all(in folder: URL) -> [(id: String, theme: ThemeFile)] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let themes = files.filter { $0.pathExtension == "plaintheme" }.compactMap { file -> (id: String, theme: ThemeFile)? in
            guard let data = try? data(at: file), let theme = try? ThemeFile(data) else { return nil }
            return (file.deletingPathExtension().lastPathComponent, theme)
        }
        func place(_ id: String) -> Int { first.firstIndex(of: id) ?? first.count }
        return themes.sorted {
            (place($0.id), $0.theme.name.lowercased(), $0.id) < (place($1.id), $1.theme.name.lowercased(), $1.id)
        }
    }

    /// The colours for light or for dark. Nil where this theme has none: Plain's own look.
    package func side(dark isDark: Bool) -> Side? { isDark ? dark : light }
}
