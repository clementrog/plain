import AppKit
import PlainKit
import SwiftUI

/// The fonts to choose from: the system's four, then the Mac's families, each name in its own font, under a field
/// to type in. The arrows move, Return or a click chooses and closes, Esc closes. For a theme, None comes first.
struct FontMenu: View {
    /// A row: a font, or None.
    fileprivate struct Item: Hashable {
        let face: Theme.Face?
        var name: String { face?.name ?? "None" }
    }

    private let chosen: Item
    private let offersNone: Bool
    private let choose: (Theme.Face?) -> Void
    @State private var typed = ""
    /// The row Return takes: the first of those found, then where the arrows or the pointer go.
    @State private var marked: Item?
    /// Where the pointer was at the last key: rows that move under it do not take the mark.
    @State private var pointer = NSPoint.zero
    @FocusState private var hasKeys: Bool
    @Environment(\.dismiss) private var dismiss

    init(chosen: Theme.Face?, offersNone: Bool = false, choose: @escaping (Theme.Face?) -> Void) {
        (self.chosen, self.offersNone, self.choose) = (Item(face: chosen), offersNone, choose)
    }

    private static let rowHeight: CGFloat = 40, lineHeight: CGFloat = 11, edge: CGFloat = 6, tallest: CGFloat = 318

    var body: some View {
        let families = found(FontFamilies.shared.all.map(\.face)), system = found((offersNone ? [nil] : []) + Fonts.system)
        // What was typed leaves one list.
        let hasLine = words.isEmpty && !families.isEmpty
        ScrollViewReader { list in
            VStack(spacing: 0) {
                HStack(spacing: 9) {
                    Image(systemName: "magnifyingglass").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("Search", text: $typed, prompt: Text("Search")).labelsHidden().textFieldStyle(.plain).font(.system(size: 14))
                        // The row it opens from sets its text to the right.
                        .foregroundStyle(Color.primary).multilineTextAlignment(.leading)
                        .focused($hasKeys)
                        .onSubmit { take(words.isEmpty ? marked ?? chosen : marked) }
                        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                            move(press.key == .upArrow ? -1 : 1, in: system + families, list)
                            return .handled
                        }
                }
                .padding(.horizontal, 18)
                .frame(height: 44)
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(system, id: \.self) { row($0) }
                        if hasLine { Divider().padding(.horizontal, 12).frame(height: Self.lineHeight) }
                        ForEach(families, id: \.self) { row($0) }
                    }
                    .padding(Self.edge)
                }
                .frame(height: min(Self.tallest, CGFloat(max(system.count + families.count, 1)) * Self.rowHeight
                                    + (hasLine ? Self.lineHeight : 0) + 2 * Self.edge))
                .overlay {
                    if system.isEmpty, families.isEmpty { Text("No font matches.").font(.system(size: 14)).foregroundStyle(.secondary) }
                }
                // As the families arrive: the chosen one shows, however far down, or the first one found for what was typed before them.
                .onChange(of: families.count, initial: true) {
                    guard marked == nil else { return }
                    if !words.isEmpty { marked = (system + families).first }
                    else if families.contains(chosen) { list.scrollTo(chosen, anchor: .center) }
                }
                .onChange(of: typed) {
                    pointer = NSEvent.mouseLocation
                    marked = words.isEmpty ? nil : (system + families).first
                    if let first = (system + families).first { list.scrollTo(first, anchor: .top) }
                }
            }
        }
        .frame(width: 248)
        .onAppear {
            FontFamilies.shared.read()
            hasKeys = true
        }
    }

    private var words: String { typed.trimmingCharacters(in: .whitespaces) }

    private func found(_ faces: [Theme.Face?]) -> [Item] {
        let items = faces.map(Item.init)
        return words.isEmpty ? items : items.filter { $0.name.range(of: words, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    private func row(_ item: Item) -> some View {
        FontRow(item: item, isChosen: item == chosen, isMarked: item == marked) { take(item) }
            .frame(height: Self.rowHeight)
            .onHover { if $0, NSEvent.mouseLocation != pointer { marked = item } }
    }

    private func move(_ way: Int, in items: [Item], _ list: ScrollViewProxy) {
        guard !items.isEmpty else { return }
        pointer = NSEvent.mouseLocation
        let at = items.firstIndex(of: marked ?? chosen) ?? (way > 0 ? -1 : items.count)
        let next = items[min(max(at + way, 0), items.count - 1)]
        marked = next
        list.scrollTo(next)
        AccessibilityNotification.Announcement(next.name).post()
    }

    private func take(_ item: Item?) {
        guard let item else { return NSSound.beep() }
        dismiss()
        choose(item.face)
    }
}

/// A font's name in that font, and a check on the chosen one.
private struct FontRow: View {
    let item: FontMenu.Item
    let isChosen: Bool
    let isMarked: Bool
    let take: () -> Void

    var body: some View {
        Button(action: take) {
            HStack(spacing: 8) {
                Text(item.name).font(font).foregroundStyle(Color.primary).lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 0)
                if isChosen { Image(systemName: "checkmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.accentColor) }
            }
            .padding(.horizontal, 12)
            .frame(maxHeight: .infinity)
            .background { if isMarked { RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.06)) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityLabel(item.name)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private var font: Font {
        switch item.face {
        // Opened already, off the main thread.
        case .family(let name)?: FontFamilies.shared.font(of: .family(name)).map { Font($0) } ?? .system(size: 18)
        case let face: (face ?? .sans).font(18)
        }
    }
}

/// The Mac's font families by name, but those the system hides and those without Latin letters, each with the font
/// its name is drawn in. Opening so many fonts takes a part of a second: it is done off the main thread, as Settings
/// comes to the front, and never at launch.
@MainActor @Observable
final class FontFamilies {
    static let shared = FontFamilies()
    private(set) var all: [(face: Theme.Face, font: CTFont)] = []
    @ObservationIgnored private var fonts: [Theme.Face: CTFont] = [:]
    @ObservationIgnored private var isReading = false
    /// Families already opened and left out.
    @ObservationIgnored private var left: Set<String> = []

    func font(of face: Theme.Face) -> CTFont? { fonts[face] }

    /// For a check: as before the first reading.
    func forget() { (all, fonts) = ([], [:]) }

    /// Reads the list again, and opens only the fonts that are new in it.
    func read() {
        guard !isReading else { return }
        isReading = true
        let (known, left) = (fonts, left)
        Task {
            let (read, out) = await DispatchQueue.global(qos: .userInitiated).run { Self.read(known, leaving: left) }
            isReading = false
            self.left = out
            guard read.map(\.face) != all.map(\.face) else { return }
            fonts = Dictionary(uniqueKeysWithValues: read.map { ($0.face, $0.font) })
            all = read
        }
    }

    nonisolated private static func read(_ known: [Theme.Face: CTFont], leaving left: Set<String>) -> ([(face: Theme.Face, font: CTFont)], Set<String>) {
        var left = left
        let names = (CTFontManagerCopyAvailableFontFamilyNames() as? [String] ?? []).filter { !$0.hasPrefix(".") && !left.contains($0) }
        let read = names.compactMap { name -> (face: Theme.Face, font: CTFont)? in
            if let font = known[.family(name)] { return (.family(name), font) }
            guard let font = NSFont(descriptor: NSFontDescriptor(fontAttributes: [.family: name]), size: 18), writesLatin(font) else {
                left.insert(name)
                return nil
            }
            // Its first line is the slow one.
            _ = CTLineGetImageBounds(CTLineCreateWithAttributedString(NSAttributedString(string: name, attributes: [.font: font])), nil)
            return (.family(name), font)
        }
        return (read.sorted { $0.face.name.localizedStandardCompare($1.face.name) == .orderedAscending }, left)
    }

    /// A font of signs may have them in the place of letters.
    nonisolated static func writesLatin(_ font: CTFont) -> Bool {
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz".utf16)
        var glyphs = [CGGlyph](repeating: 0, count: letters.count)
        return CTFontGetGlyphsForCharacters(font, letters, &glyphs, letters.count)
            && CTFontGetSymbolicTraits(font).intersection(.traitClassMask) != CTFontSymbolicTraits(rawValue: 12 << 28)
    }
}
