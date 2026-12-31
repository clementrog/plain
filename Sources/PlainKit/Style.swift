#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

extension NSAttributedString.Key {
    /// The `Style` of a character, stored as a number. Drawing reads it. It never changes the text.
    package static let plainStyle = NSAttributedString.Key("PlainStyle")
}

/// How one character is drawn. One value per UTF-16 unit of the text.
package struct Style: OptionSet, Hashable {
    package let rawValue: UInt64
    package init(rawValue: UInt64) { self.rawValue = rawValue }

    static let bold = Style(rawValue: 1 << 0)
    static let italic = Style(rawValue: 1 << 1)
    static let strike = Style(rawValue: 1 << 2)
    /// Inline code: a faint background behind the characters.
    package static let code = Style(rawValue: 1 << 3)
    /// The text of a link or the alt of an image: link colour, underlined.
    static let link = Style(rawValue: 1 << 4)
    /// A bare URL: link colour.
    static let url = Style(rawValue: 1 << 5)
    /// Always drawn, dimmed: fence lines, rules, pipes, front matter, a marker alone on its line.
    static let dim = Style(rawValue: 1 << 6)
    /// Quote text.
    static let secondary = Style(rawValue: 1 << 7)
    /// A marker inside a line of text. Not drawn, unless its line is the revealed one: then dimmed.
    package static let marker = Style(rawValue: 1 << 8)
    /// A line of a code block: a faint background across the whole line.
    package static let codeBlock = Style(rawValue: 1 << 9)
    /// Front matter and HTML: nothing in there is looked at. Used while styling only, never stored.
    static let raw = Style(rawValue: 1 << 10)
    /// Drawn in the mono font whatever the font of the text: front matter, HTML blocks, the
    /// characters before the text of a list item or a quote, the pipes of a table.
    package static let mono = Style(rawValue: 1 << 11)
    /// The `-` `*` `+` of a list item: drawn as a bullet, unless its line is the revealed one.
    static let bullet = Style(rawValue: 1 << 12)
    /// The three characters of a task box, `[ ]` or `[x]`: drawn as a checkbox, unless revealed.
    static let box = Style(rawValue: 1 << 13)
    /// With `box`: the box is ticked.
    static let done = Style(rawValue: 1 << 14)
    /// The `>` of a quote: drawn as a bar down the side of the line, unless revealed.
    static let quoteMark = Style(rawValue: 1 << 15)
    /// A fence line of a code block, ```` ```swift ```` or ```` ``` ````: a whole line, with only its
    /// language drawn, at the right of the band, unless revealed. Its height never changes.
    static let fence = Style(rawValue: 1 << 26)
    /// The fence itself and what follows it on its line: hidden like a marker, so it takes no room
    /// and a long info string cannot wrap the line. What comes before it (an indent, the `>`
    /// of a quote) keeps its room, so the bars of a quote stay where they are on the other lines.
    static let fenceText = Style(rawValue: 1 << 27)
    /// A thematic break, `---`, or the `===` or `---` row under a heading: with `marker`, its characters
    /// are hidden and a thin rule is drawn across the line, unless its line is the revealed one.
    static let rule = Style(rawValue: 1 << 30)
    /// Every line of a level 1 or 2 heading but its underline row: drawn a step larger. The level
    /// field says which, 0 for level 1 and 1 for level 2.
    static let large = Style(rawValue: 1 << 31)
    /// Every character of a note, `<!-- note: … -->`: with `marker`, hidden (see `foldedNote`).
    package static let note = Style(rawValue: 1 << 28)
    /// The first character of a note: the note's mark is drawn in its place.
    package static let noteStart = Style(rawValue: 1 << 29)
    /// With `marker`: a marker of an inline element (bold, italic, struck, code, a link, a note).
    /// On the revealed line it is drawn only when the caret is in or next to its element.
    static let inline = Style(rawValue: 1 << 32)
    /// Every character of the first line of a list item that directly follows another item of its
    /// list, with no blank line between: the line has `Theme.itemSpace` of room above it.
    static let itemGap = Style(rawValue: 1 << 33)
    /// Every character of the marker of a table of contents, `<!-- toc h2-h3 -->`: with `marker`,
    /// hidden. Off the revealed line its line takes no room at all, so the list seems to stand alone.
    package static let tocMarker = Style(rawValue: 1 << 34)
    /// Every character of a note alone on its line right above a code block or a table, with `note`:
    /// off the revealed line its line takes no room, as the marker of a table of contents, and its
    /// mark is drawn in the right margin beside the block (see Notes.swift).
    package static let blockNote = Style(rawValue: 1 << 35)
    /// Every character of the line of an image of an Excalidraw file: one line, as a fence's, so that
    /// showing its source never moves the drawing.
    static let diagram = Style(rawValue: 1 << 36)
    /// Every character of a note, with `note`, but of one on a block: it stays its mark on the
    /// revealed line too, on the Mac. Its comment is never shown.
    static let foldedNote = Style(rawValue: 1 << 38)
    /// The words a note names as those it is about: on a soft amber tint.
    package static let noted = Style(rawValue: 1 << 39)

#if canImport(UIKit)
    /// Phone tables use the compact reader font, including while measuring their columns.
    static let phoneTable = Style(rawValue: 1 << 37)
#endif

    /// Bits 16 to 21 hold a number, not a flag: how many character cells the wrapped lines of
    /// this source line are indented by.
    package static let indentShift: UInt64 = 16
    static let maxIndent = 40
    var indent: Int { Int((rawValue >> Self.indentShift) & 0x3F) }

    /// Bits 22 and 23 hold the nesting level of a bullet, from 0, counted modulo 3: •, ◦, ▪. With
    /// `large`, which never shares a character with a bullet, the heading level less one (1 to 3).
    static let levelShift: UInt64 = 22
    var level: Int { Int((rawValue >> Self.levelShift) & 0x3) }

    /// Bits 24 and 25 hold how much room a heading line has above it, 0 to 3: more for a higher level.
    static let spaceShift: UInt64 = 24
    var space: Int { Int((rawValue >> Self.spaceShift) & 0x3) }

    /// How much larger than the text this is drawn: a level 1, 2 or 3 heading.
    var sizeStep: CGFloat { contains(.large) ? Theme.headingStep(level: level + 1) : 0 }

    private static var cache: [UInt64: [NSAttributedString.Key: Any]] = [:]

    /// The font of the text changed: every style is drawn anew.
    static func forgetAttributes() { cache.removeAll() }

    /// The drawing attributes for this style. Main thread only.
    var attributes: [NSAttributedString.Key: Any] {
        if let known = Self.cache[rawValue] { return known }
        var attributes = Theme.base
        // A line of a code block starts its text a little in from its band, which starts at the
        // left edge of the text. Not in a quote: its bar stays in line with the bars around it.
        let codeInset = contains(.codeBlock) && !contains(.quoteMark) ? Theme.codeInset : 0
        if indent > 0 || space > 0 || codeInset > 0 || contains(.itemGap) || contains(.fence) {
            // A fence line never wraps, shown as typed or not: one line, cut at the right edge. The
            // source of a drawing wraps like any text when its line is revealed (12 Dec 2026).
            attributes[.paragraphStyle] = Theme.paragraph(headIndent: CGFloat(indent) * Theme.advance + codeInset,
                                                          firstLineHeadIndent: codeInset, spaceBefore: spaceBefore,
                                                          lineBreakMode: contains(.fence) ? .byClipping : .byWordWrapping)
        }
        let hidden = contains(.marker)
        // Code, and what is marked mono, is in the mono font. A hidden marker is drawn neither
        // bold nor italic when its line is revealed.
        attributes[.font] = Theme.font(bold: !hidden && contains(.bold), italic: !hidden && contains(.italic),
                                       mono: !intersection([.mono, .code, .codeBlock]).isEmpty, step: sizeStep)
#if canImport(UIKit)
        if contains(.phoneTable) {
            let font=UIFont.systemFont(ofSize:Theme.scaled(15),weight:!hidden && contains(.bold) ? .bold : .regular)
            if !hidden,contains(.italic),let descriptor=font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.traitItalic)) {
                attributes[.font]=UIFont(descriptor:descriptor,size:Theme.scaled(15))
            } else { attributes[.font]=font }
        }
        if contains(.codeBlock) {
            let paragraph=(attributes[.paragraphStyle] as! NSParagraphStyle).mutableCopy() as! NSMutableParagraphStyle
            paragraph.minimumLineHeight=Theme.scaled(20);paragraph.maximumLineHeight=Theme.scaled(20)
            paragraph.tailIndent = -36 // Keep code clear of the copy target on every wrapped line.
            attributes[.paragraphStyle]=paragraph
        }
#endif
        if hidden || contains(.dim) {
            attributes[.foregroundColor] = NSColor.tertiaryLabelColor
        } else if contains(.link) || contains(.url) {
            attributes[.foregroundColor] = NSColor.linkColor
        } else if contains(.secondary) {
            attributes[.foregroundColor] = NSColor.secondaryLabelColor
        }
        if !hidden {
            if contains(.link) { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            if contains(.strike) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            // The faint background of inline code is drawn by the layout manager, behind its
            // characters only: as an attribute, a run that wraps is filled out to both edges.
        }
        if rawValue != 0 { attributes[.plainStyle] = NSNumber(value: rawValue) }
        Self.cache[rawValue] = attributes
        return attributes
    }

    /// Not drawn and given no room, unless its line is the revealed one: a marker, a code fence.
    package var isHidden: Bool { !intersection([.marker, .fenceText]).isEmpty }

    /// The room above the first drawn line of this character's line: a heading's, or a list item's.
    var spaceBefore: CGFloat { Theme.headingSpace[space] + (contains(.itemGap) ? Theme.itemSpace : 0) }

    /// The font this style draws with.
    var font: NSFont { attributes[.font] as! NSFont }

    package static func of(_ attributeValue: Any?) -> Style {
        Style(rawValue: (attributeValue as? NSNumber)?.uint64Value ?? 0)
    }
}
