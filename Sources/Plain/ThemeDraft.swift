import AppKit
import PlainKit
import SwiftUI

/// A theme as the window of New Theme… and Edit… has it: the colours of its file as they are written, before any is
/// made readable. An edited file keeps what was not changed here, and the keys Plain does not know, as they were.
@MainActor @Observable
final class ThemeDraft {
    var name = ""
    var author = ""
    /// As the file has it: this Mac may not have that font.
    var font: String?
    private var light: ThemeColors
    private var dark: ThemeColors
    /// The roles given another colour here.
    @ObservationIgnored private var changed: [Bool: Set<String>] = [:]
    /// The file that is edited. Empty for a new one.
    @ObservationIgnored private let file: [String: Any]

    /// A new theme, with the colours and the font of the one that is on.
    init(from theme: String) {
        file = [:]
        let (top, read) = Self.read(theme)
        font = read?.font
        (light, dark) = (Self.colors(of: top, read, dark: false), Self.colors(of: top, read, dark: true))
    }

    /// One of yours.
    init(editing id: String) throws {
        let data = try ThemeFile.data(at: Looks.url(of: id)), theme = try ThemeFile(data)
        file = try ThemeFile.top(of: data)
        (name, author, font) = (theme.name, theme.author ?? "", theme.font)
        (light, dark) = (Self.colors(of: file, theme, dark: false), Self.colors(of: file, theme, dark: true))
    }

    private static func read(_ id: String) -> ([String: Any], ThemeFile?) {
        guard !id.isEmpty, let data = try? ThemeFile.data(at: Looks.url(of: id)), let theme = try? ThemeFile(data),
              let top = try? ThemeFile.top(of: data) else { return ([:], nil) }
        return (top, theme)
    }

    /// The eight of a side: those written in the file, then what Plain makes of the ones it leaves out.
    private static func colors(of top: [String: Any], _ theme: ThemeFile?, dark: Bool) -> ThemeColors {
        let written = (top[dark ? "dark" : "light"] as? [String: Any] ?? [:]).compactMapValues { ($0 as? String).flatMap(ThemeFile.Color.init) }
        return (theme?.side(dark: dark) ?? .plain(dark: dark)).colors.merging(written.filter { ThemeFile.roles.contains($0.key) }) { $1 }
            .mapValues(asWritten)
    }

    /// To the nearest code, as the file will have it: the sample shows what is saved.
    private static func asWritten(_ color: ThemeFile.Color) -> ThemeFile.Color { ThemeFile.Color(color.hex) ?? color }

    // MARK: What the window shows

    /// As Plain will draw it.
    func side(dark isDark: Bool) -> ThemeFile.Side { ThemeFile.Side(isDark ? dark : light) ?? .plain(dark: isDark) }
    func color(_ role: String, dark isDark: Bool) -> ThemeFile.Color { (isDark ? dark : light)[role] ?? .black }

    func set(_ role: String, dark isDark: Bool, to color: ThemeFile.Color) {
        // A color well gives back the colour it was given, a hair apart.
        guard color.hex != self.color(role, dark: isDark).hex else { return }
        changed[isDark, default: []].insert(role)
        if isDark { dark[role] = Self.asWritten(color) } else { light[role] = Self.asWritten(color) }
    }

    var fileName: String { name.trimmingCharacters(in: .whitespaces) }

    // MARK: Its file

    func data(named name: String) throws -> Data {
        var top = file
        func set(_ key: String, _ value: String?) {
            let value = value?.trimmingCharacters(in: .whitespaces) ?? ""
            top[key] = value.isEmpty ? nil : value
        }
        set("name", name)
        set("author", author)
        set("font", font)
        for (key, colors, isDark) in [("light", light, false), ("dark", dark, true)] {
            let changed = changed[isDark] ?? []
            if var side = top[key] as? [String: Any] {
                for role in changed { side[role] = colors[role]?.hex }
                top[key] = side
            } else if file.isEmpty || !changed.isEmpty {
                top[key] = colors.mapValues(\.hex)
            }
        }
        let data = ThemeFile.data(of: top)
        _ = try ThemeFile(data)
        return data
    }
}
