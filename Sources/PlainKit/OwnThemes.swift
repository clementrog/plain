import Foundation

/// The themes someone made or added, on the Mac and on the iPhone: one `.plaintheme` file each, in a folder of
/// their own. Each is known by the name of its file, with a mark that tells it from a theme in the app.
package struct OwnThemes {
    package let folder: URL
    /// The names that are not free: Plain, and the themes in the app.
    package let taken: [String]

    package init(folder: URL, taken: [String]) { (self.folder, self.taken) = (folder, taken) }

    private static let mark = "yours/"
    package static func holds(_ id: String) -> Bool { id.hasPrefix(mark) }
    package func url(of id: String) -> URL { folder.appendingPathComponent(id.dropFirst(Self.mark.count) + ".plaintheme") }

    /// By name. A file that is not a theme is left out.
    package var all: [(id: String, theme: ThemeFile)] { ThemeFile.all(in: folder).map { (Self.mark + $0.id, $0.theme) } }

    // MARK: One that someone sent

    /// A theme to add, and the one of yours it replaces. Nothing is kept before `add`.
    package struct Arrival {
        package let theme: ThemeFile
        package let replaces: String?
        fileprivate let data: Data
    }

    /// Reads a file to add. With the name of a theme in the app, it gets a 2 after it.
    package func arrival(_ data: Data) throws -> Arrival {
        var (data, theme) = (data, try ThemeFile(data))
        if taken.contains(where: { Self.same($0, theme.name) }) {
            var top = try ThemeFile.top(of: data)
            top["name"] = theme.name + " 2"
            data = ThemeFile.data(of: top)
            theme = try ThemeFile(data)
        }
        return Arrival(theme: theme, replaces: all.first { Self.same($0.theme.name, theme.name) }?.id, data: data)
    }

    /// Keeps it, and says what it is known by.
    package func add(_ arrival: Arrival) throws -> String { try save(arrival.data, named: arrival.theme.name, over: arrival.replaces) }

    // MARK: Keeping and deleting

    /// Writes a theme, in the place of one of yours or as a new file, and says what it is known by. One that has
    /// another name than before gets a file of that name.
    package func save(_ data: Data, named name: String, over old: String? = nil) throws -> String {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let old {
            let before = try? ThemeFile(ThemeFile.data(at: url(of: old)))
            guard let before, !Self.same(before.name, name) else {
                try data.write(to: url(of: old), options: .atomic)
                return old
            }
        }
        // What a file's name cannot hold, or would hide it.
        let base = String(name.map { "/:".contains($0) ? "-" : $0 }.drop { $0 == "." })
        let id = Self.numbered(base.isEmpty ? "Theme" : base) { FileManager.default.fileExists(atPath: url(of: Self.mark + $0).path) }
        try data.write(to: url(of: Self.mark + id), options: .atomic)
        if let old { try FileManager.default.removeItem(at: url(of: old)) }
        return Self.mark + id
    }

    /// This name, or with a number after it when a theme in the app or another of yours has it.
    package func free(_ name: String, for id: String? = nil) -> String {
        let names = taken + all.filter { $0.id != id }.map(\.theme.name)
        return Self.numbered(name) { one in names.contains { Self.same($0, one) } }
    }

    package func delete(_ id: String) throws { try Self.discard(url(of: id)) }

    /// To the Mac's Trash. An iPhone has none. The checks put theirs in its place.
    package static var discard: (URL) throws -> Void = { file in
        #if os(macOS)
        try FileManager.default.trashItem(at: file, resultingItemURL: nil)
        #else
        try FileManager.default.removeItem(at: file)
        #endif
    }

    /// As the names of files are compared.
    private static func same(_ one: String, _ other: String) -> Bool { one.compare(other, options: .caseInsensitive) == .orderedSame }

    private static func numbered(_ name: String, _ isTaken: (String) -> Bool) -> String {
        var (found, number) = (name, 1)
        while isTaken(found) {
            number += 1
            found = ThemeFile.plain(name, longest: ThemeFile.longestName - " \(number)".count) + " \(number)"
        }
        return found
    }
}

/// The font of the text: yours, or that of the theme chosen. A theme never changes yours, so a theme without a font
/// brings it back. A font picked while a theme is on wins over the theme's, until a theme is picked.
package struct FontChoice<Face: Equatable> {
    package private(set) var yours: Face
    /// The theme's font. Nil without one, and when this device does not have it.
    package private(set) var theme: Face?
    package private(set) var yoursWins: Bool

    package init(yours: Face, theme: Face? = nil, yoursWins: Bool = false) {
        (self.yours, self.theme, self.yoursWins) = (yours, theme, yoursWins)
    }

    package var shown: Face { yoursWins ? yours : theme ?? yours }

    package mutating func pick(_ face: Face) { (yours, yoursWins) = (face, true) }
    package mutating func pick(themeWith face: Face?) { (theme, yoursWins) = (face, false) }
}
