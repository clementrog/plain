#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

extension Theme {
    /// The font of the text, on the Mac and on the iPhone. Code, front matter, HTML blocks, the characters before the
    /// text of a list item or a quote, and the pipes of a table are in the mono font whatever this is:
    /// System Mono, or the family chosen when it is a monospaced one.
    package enum Face: Hashable, RawRepresentable {
        case mono, sans, serif, rounded
        /// A font family of this device, by its name: "Georgia".
        case family(String)

        /// As it is stored.
        package init(rawValue: String) {
            self = switch rawValue {
            case "mono": .mono
            case "sans": .sans
            case "serif": .serif
            case "rounded": .rounded
            default: .family(rawValue)
            }
        }
        package var rawValue: String {
            switch self {
            case .mono: "mono"
            case .sans: "sans"
            case .serif: "serif"
            case .rounded: "rounded"
            case .family(let name): name
            }
        }

        /// A font by its name in a list or in a theme's file: "System Serif", "Georgia".
        package init(named name: String) {
            self = [Face.mono, .sans, .serif, .rounded].first { $0.name == name } ?? .family(name)
        }
        /// As it is listed.
        package var name: String {
            switch self {
            case .mono: "System Mono"
            case .sans: "System Sans"
            case .serif: "System Serif"
            case .rounded: "System Rounded"
            case .family(let name): name
            }
        }
    }

    /// Every letter, digit and sign of ASCII has the same width. Measured: a font's own word for it is not always
    /// there, and says nothing of a letter the font does not have.
    static func isMonospaced(_ font: NSFont) -> Bool {
        let characters = (0x20...0x7E).map { UniChar($0) }
        var glyphs = [CGGlyph](repeating: 0, count: characters.count), sizes = [CGSize](repeating: .zero, count: characters.count)
        guard CTFontGetGlyphsForCharacters(font as CTFont, characters, &glyphs, characters.count) else { return false }
        CTFontGetAdvancesForGlyphs(font as CTFont, .horizontal, glyphs, &sizes, characters.count)
        return sizes.allSatisfy { abs($0.width - sizes[0].width) < 0.01 }
    }
}
