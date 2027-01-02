import AppKit
import PlainKit
import SwiftUI

/// The eight colours of a side by their names in the file, as they are written there.
typealias ThemeColors = [String: ThemeFile.Color]

extension ThemeFile.Side {
    /// A side with these colours, those that carry words made readable. Nil without the three it needs.
    init?(_ colors: ThemeColors) {
        guard let page = colors["page"], let text = colors["text"], let accent = colors["accent"] else { return nil }
        self.init(page: page, panel: colors["panel"], text: text, muted: colors["muted"], accent: accent,
                  note: colors["note"], added: colors["added"], removed: colors["removed"])
    }

    /// Plain's own look, for the side a theme does not have: the system's colours, as they are on this Mac.
    static func plain(dark: Bool) -> ThemeFile.Side {
        var colors: ThemeColors = [:]
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            func color(_ name: NSColor, on page: ThemeFile.Color = .white) -> ThemeFile.Color? {
                ThemeFile.Color(name).map { $0.on(page) }
            }
            let page = color(.textBackgroundColor) ?? (dark ? .black : .white)
            colors = ["page": page, "panel": color(.windowBackgroundColor), "text": color(.textColor),
                      "muted": color(.secondaryLabelColor, on: page), "accent": color(.linkColor)].compactMapValues { $0 }
        }
        return ThemeFile.Side(colors) ?? ThemeFile.Side(["page": dark ? .black : .white, "text": dark ? .white : .black, "accent": dark ? .white : .black])!
    }

    /// The eight, for a theme that starts from this one.
    var colors: ThemeColors {
        ["page": page, "panel": panel, "text": text, "muted": muted, "accent": accent, "note": note, "added": added, "removed": removed]
    }
}

extension ThemeFile.Color {
    /// Nil for a colour that has no red, green and blue, such as a pattern.
    init?(_ color: NSColor) {
        guard let color = color.usingColorSpace(.sRGB) else { return nil }
        func part(_ value: CGFloat) -> Double { Double(min(max(value, 0), 1)) }
        self = ThemeFile.Color(part(color.redComponent), part(color.greenComponent), part(color.blueComponent)).at(part(color.alphaComponent))
    }
}

extension Color {
    init(_ color: ThemeFile.Color) { self.init(nsColor: NSColor(color)) }
}

extension Theme.Face {
    /// For a sample of a theme: this font at any size.
    func font(_ size: CGFloat) -> Font {
        switch self {
        case .mono: .system(size: size, design: .monospaced)
        case .sans: .system(size: size)
        case .serif: .system(size: size, design: .serif)
        case .rounded: .system(size: size, design: .rounded)
        case .family(let name): .custom(name, fixedSize: size)
        }
    }
}

/// A short note in the colours and the font of a theme, as Plain draws one: a title, a link, tasks, new words and a
/// note. Large, in the window of a theme, it has the card of a note and the changes under it. It is as high for any
/// name and in any font: a window does not move while a name is typed.
struct ThemeSample: View {
    let name: String
    let side: ThemeFile.Side
    let face: Theme.Face
    var isLarge = false

    private var size: CGFloat { isLarge ? 15 : 14 }
    private var line: CGFloat { isLarge ? 24 : 22 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: isLarge ? 10 : 9) {
                Text(name).font(face.font(isLarge ? 32 : 34)).bold().tracking(isLarge ? -0.5 : -0.7)
                    .lineLimit(2).minimumScaleFactor(0.4).frame(height: isLarge ? 40 : 41, alignment: .leading)
                // In a wide font, without the last sentence.
                ViewThatFits(in: .vertical) {
                    words(isWhole: true).lineLimit(nil)
                    words(isWhole: false)
                }
                .lineLimit(isLarge ? 4 : 2).lineHeight(.exact(points: line))
                .frame(height: line * (isLarge ? 4 : 2), alignment: .topLeading)
                .padding(.bottom, isLarge ? 6 : 7)
                task(isDone: true) { Text("Pay the rent").foregroundStyle(Color(side.muted)) }
                task { HStack(spacing: isLarge ? 3 : 2) { Text("Buy bread"); Text("and figs").modifier(Tint(color: side.addedTint)) } }
                task {
                    HStack(spacing: 9) {
                        Text("Call Rosa").modifier(Tint(color: side.noteTint))
                        Image(systemName: "bubble.left.fill").font(.system(size: size - 1)).foregroundStyle(Color(side.note))
                        if isLarge {
                            Text("Before noon").font(.system(size: 13)).lineHeight(.exact(points: 18)).padding(.vertical, 3).padding(.horizontal, 9)
                                .background(Color(side.panel), in: RoundedRectangle(cornerRadius: 7))
                                .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Color(side.line)) }
                                .shadow(color: .black.opacity(0.1), radius: 5, y: 3)
                        }
                    }
                }
            }
            .font(face.font(size))
            .lineLimit(1)
            .padding(.horizontal, isLarge ? 24 : 20).padding(.top, isLarge ? 22 : 18).padding(.bottom, 20)
            Spacer(minLength: 0)
            if isLarge { edits }
        }
        .foregroundStyle(Color(side.text))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(side.page))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sample")
    }

    private func words(isWhole: Bool) -> Text {
        func link(_ words: String) -> Text { Text(words).foregroundStyle(Color(side.accent)).underline() }
        return isLarge
            ? Text("We left \(Text("before seven").bold()) and took \(link("last year’s road")) by the water. Nobody spoke until the second coffee, which is \(Text("how it should be").italic()).\(isWhole ? " By noon the fog was gone." : "")")
            : Text("\(link("Last year’s road")) again, by the water.")
    }

    private func task(isDone: Bool = false, @ViewBuilder _ words: () -> some View) -> some View {
        HStack(spacing: 9) {
            let box = RoundedRectangle(cornerRadius: size * 0.29)
            Group {
                if isDone {
                    box.fill(Color(side.accent)).overlay { Image(systemName: "checkmark").font(.system(size: size * 0.6, weight: .bold)).foregroundStyle(Color(side.page)) }
                } else {
                    box.strokeBorder(Color(side.muted), lineWidth: 1.2)
                }
            }
            .frame(width: size + 1, height: size + 1)
            words().frame(height: line)
        }
    }

    /// Behind words that are new, or that have a note.
    private struct Tint: ViewModifier {
        let color: ThemeFile.Color
        func body(content: Content) -> some View {
            content.frame(maxHeight: .infinity).padding(.horizontal, 4).background(Color(color), in: RoundedRectangle(cornerRadius: 5))
        }
    }

    private var edits: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Review Edits").fontWeight(.semibold)
            VStack(spacing: 0) {
                edit("−", side.removed, "Buy bread", side.removedRow)
                edit("+", side.addedSign, "Buy bread and figs", side.addedRow)
            }
            .clipShape(RoundedRectangle(cornerRadius: 7))
        }
        .font(.system(size: 13)).lineHeight(.exact(points: 18))
        .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 18)
        .overlay(alignment: .top) { Color(side.line).frame(height: 1) }
    }

    private func edit(_ sign: String, _ color: ThemeFile.Color, _ words: String, _ row: ThemeFile.Color) -> some View {
        HStack(spacing: 8) {
            Text(sign).foregroundStyle(Color(color)).frame(width: 9)
            Text(words)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4).padding(.horizontal, 10).background(Color(row))
    }
}
