#if os(macOS)
import AppKit

/// One size for the text (View > Bigger and Smaller), steps larger for level 1 to 3 headings, one line
/// height, and a choice of two system fonts. System colours only, so light and dark follow the system.
package enum Theme {
    /// The font of the text: View > Font. Code, front matter, HTML blocks, the characters before the
    /// text of a list item or a quote, and the pipes of a table are in the mono font whatever this is.
    package enum Face: String {
        case mono, sans
    }

    package private(set) static var face: Face = .mono

    /// Changes the font of the text for what is styled from now on. `Fonts.choose` changes the open tabs.
    package static func use(_ face: Face) {
        guard face != self.face else { return }
        self.face = face
        Style.forgetAttributes()
    }

    /// View > Bigger, Smaller and Actual Size: the sizes of the text, in points. 13 is Actual Size.
    package static let sizes: [CGFloat] = [11, 12, 13, 14, 15, 16, 18, 20, 24]
    package static let actualSize: CGFloat = 13

    /// The size of the text. Everything measured from the text (the line height, a heading's step and
    /// room above, a table row's padding, the code inset, the column) is its value at 13 times
    /// `fontSize / 13`. Strokes and corner radii stay as they are.
    package private(set) static var fontSize: CGFloat = actualSize
    package private(set) static var lineHeight: CGFloat = 20

    /// Changes the size of the text for what is styled from now on. `PlainEditorView.fontSize` changes the open views.
    package static func use(size: CGFloat) {
        guard size != fontSize, size > 0 else { return }
        fontSize = size
        measure()
        Style.forgetAttributes()
    }

    /// A length of the text at 13 pt, at the size of the text now, whole points.
    package static func scaled(_ length: CGFloat) -> CGFloat { (length * fontSize / actualSize).rounded() }

    package private(set) static var mono = NSFont.monospacedSystemFont(ofSize: actualSize, weight: .regular)
    private static var monoBold = NSFont.monospacedSystemFont(ofSize: actualSize, weight: .bold)
    private static var monoItalic = NSFontManager.shared.convert(mono, toHaveTrait: .italicFontMask)
    private static var monoBoldItalic = NSFontManager.shared.convert(monoBold, toHaveTrait: .italicFontMask)
    package private(set) static var sans = NSFont.systemFont(ofSize: actualSize, weight: .regular)
    private static var sansBold = NSFont.systemFont(ofSize: actualSize, weight: .bold)
    private static var sansItalic = NSFontManager.shared.convert(sans, toHaveTrait: .italicFontMask)
    private static var sansBoldItalic = NSFontManager.shared.convert(sansBold, toHaveTrait: .italicFontMask)

    /// The fonts and what is measured from them, for the size now. Once per change of size, never during layout.
    private static func measure() {
        let size = fontSize
        mono = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        monoBold = NSFont.monospacedSystemFont(ofSize: size, weight: .bold)
        monoItalic = NSFontManager.shared.convert(mono, toHaveTrait: .italicFontMask)
        monoBoldItalic = NSFontManager.shared.convert(monoBold, toHaveTrait: .italicFontMask)
        sans = NSFont.systemFont(ofSize: size, weight: .regular)
        sansBold = NSFont.systemFont(ofSize: size, weight: .bold)
        sansItalic = NSFontManager.shared.convert(sans, toHaveTrait: .italicFontMask)
        sansBoldItalic = NSFontManager.shared.convert(sansBold, toHaveTrait: .italicFontMask)
        lineHeight = scaled(20)
        advance = measureAdvance()
        sansAverage = measureSansAverage()
        baseline = measureBaseline()
        headingSpace = [0, 8, 12, 16].map(scaled)
        tableRowPadding = scaled(5)
        codeInset = scaled(12)
        itemSpace = scaled(4)
        plainParagraph = paragraph()
    }

    /// The font of plain text.
    package static var font: NSFont { face == .mono ? mono : sans }

    static func font(bold: Bool, italic: Bool, mono: Bool, step: CGFloat = 0) -> NSFont {
        let isMono = mono || face == .mono
        let font = isMono ? (bold ? (italic ? monoBoldItalic : monoBold) : (italic ? monoItalic : self.mono))
            : (bold ? (italic ? sansBoldItalic : sansBold) : (italic ? sansItalic : sans))
        guard step > 0 else { return font }
        return NSFont(descriptor: font.fontDescriptor, size: fontSize + step) ?? font
    }

    /// How much larger than the text a heading is drawn, by level: a ladder for levels 1 to 3,
    /// the others the size of the text. Their line is that much taller, the room added above the text.
    /// At 13: 21, 17 and 15 for levels 1 to 3, levels 4 to 6 the size of the text, bold.
    package static func headingStep(level: Int) -> CGFloat { level <= 1 ? scaled(8) : level == 2 ? scaled(4) : level == 3 ? scaled(2) : 0 }

    /// The widest a line of text gets: about 80 characters of the font of the text. A wider window
    /// centres a column this wide, with even margins; a narrower one uses its whole width.
    static let columnCharacters: CGFloat = 80
    package static var columnWidth: CGFloat {
        // The mono font: 80 cells. The sans font: 80 of its average character, measured on a sentence.
        guard face == .sans else { return (columnCharacters * advance).rounded() }
        return (columnCharacters * sansAverage).rounded()
    }
    private static var sansAverage = measureSansAverage()
    private static func measureSansAverage() -> CGFloat {
        let sentence = "The quick brown fox jumps over the lazy dog, and reads a line of plain prose."
        return (sentence as NSString).size(withAttributes: [.font: sans]).width / CGFloat(sentence.count)
    }

    /// Width of one character cell of the mono font. The characters before the text of a list item
    /// or a quote, and the pipes of a table, are in that font in both faces: wrap indents and table
    /// edges are counted in these cells.
    package private(set) static var advance = measureAdvance()
    private static func measureAdvance() -> CGFloat { ("m" as NSString).size(withAttributes: [.font: mono]).width }

    /// Distance from the top of a line to its baseline, centring the text in the scaled line height.
    /// The two fonts have the same ascender and descender, so it is the same for both.
    private(set) static var baseline = measureBaseline()
    private static func measureBaseline() -> CGFloat {
        let natural = mono.ascender - mono.descender
        return ((lineHeight - natural) / 2 + mono.ascender).rounded()
    }

    /// Room above a heading line, by `Style.space`: a level 1 heading has the most, levels 3 to 6 the least.
    private(set) static var headingSpace: [CGFloat] = [0, 8, 12, 16]
    /// Room above and below the text of each row of a table drawn as a grid.
    package private(set) static var tableRowPadding: CGFloat = 5
    /// Room above a list item that directly follows another item of its list, so items read apart.
    package private(set) static var itemSpace: CGFloat = 4

    /// `spaceBefore` and `spaceAfter` go above the first drawn line of the paragraph and below its
    /// last: `Typesetting` adds them to those lines' heights, which scale with the font size.
    static func paragraph(headIndent: CGFloat = 0, firstLineHeadIndent: CGFloat = 0, spaceBefore: CGFloat = 0,
                          spaceAfter: CGFloat = 0, lineBreakMode: NSLineBreakMode = .byWordWrapping) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.minimumLineHeight = lineHeight
        p.maximumLineHeight = lineHeight
        p.lineBreakMode = lineBreakMode
        p.tabStops = []
        p.defaultTabInterval = advance * 4
        p.headIndent = headIndent
        p.firstLineHeadIndent = firstLineHeadIndent
        p.paragraphSpacingBefore = spaceBefore
        p.paragraphSpacing = spaceAfter
        return p
    }

    private(set) static var plainParagraph = paragraph()

    static var base: [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: NSColor.textColor, .paragraphStyle: plainParagraph]
    }

    /// Behind inline code, and across the lines of a code block.
    static let codeBackground = NSColor.quaternaryLabelColor
    /// The page is in a terminal's pane, on the terminal's own background. The faint fills and lines of
    /// a window are lost there, so these are stronger, and a code block has an edge.
    package static var inPane = false
    private static func veil(dark: CGFloat, light: CGFloat) -> NSColor {
        NSColor(name: nil) {
            $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 1, alpha: dark) : NSColor(white: 0, alpha: light)
        }
    }
    private static let paneFill = veil(dark: 0.08, light: 0.045), paneHeader = veil(dark: 0.13, light: 0.075), paneLine = veil(dark: 0.24, light: 0.19)
    private static let paneLabel = veil(dark: 0.75, light: 0.65)
    static var codeBlockBackground: NSColor { inPane ? paneFill : .quinaryLabel }
    static var tableHeaderBackground: NSColor { inPane ? paneHeader : codeBlockBackground }
    static var line: NSColor { inPane ? paneLine : .separatorColor }
    /// The language of a code block, and its copy button.
    static var fenceLabel: NSColor { inPane ? paneLabel : .tertiaryLabelColor }
    static var copyIcon: NSColor { inPane ? paneLabel : .secondaryLabelColor }
    /// How far the text of a code block starts in from the left of its band.
    package private(set) static var codeInset: CGFloat = 12

    package static let textInset = NSSize(width: 16, height: 14)
    package static let defaultWindowSize = NSSize(width: 860, height: 1000)
}

#else
import UIKit

package enum Theme {
    package enum Face: String { case mono, sans }
    package static var face: Face = .sans
    package static let actualSize: CGFloat = 17
    package private(set) static var fontSize: CGFloat = 17
    package static func use(traits:UITraitCollection) {
        let size=UIFontMetrics(forTextStyle:.body).scaledValue(for:actualSize,compatibleWith:traits)
        guard size != fontSize else { return }
        fontSize=size
        Style.forgetAttributes()
    }
    package static var lineHeight: CGFloat { scaled(26) }
    package static var mono:UIFont { UIFont.monospacedSystemFont(ofSize:scaled(14),weight:.regular) }
    package static var sans:UIFont { UIFont.systemFont(ofSize:fontSize) }
    package static var font: UIFont { sans }
    package static var advance:CGFloat { ("m" as NSString).size(withAttributes:[.font:mono]).width }
    static var baseline: CGFloat { scaled(20) }
    static var headingSpace: [CGFloat] { [0,24,32,0].map(scaled) }
    package static var tableRowPadding: CGFloat { scaled(8) }
    package static var itemSpace: CGFloat { scaled(6) }
    package static var codeInset: CGFloat { scaled(12) }
    package static let textInset = CGSize(width:20,height:14)
    static let columnWidth: CGFloat = 10000
    static let codeBackground = UIColor.quaternaryLabel
    static let noteTint = UIColor { UIColor(red:0.98,green:0.75,blue:0.22,alpha:$0.userInterfaceStyle == .dark ? 0.17 : 0.20) }
    static let codeBlockBackground = UIColor { $0.userInterfaceStyle == .dark ? UIColor.white.withAlphaComponent(0.07) : UIColor(white:0.96,alpha:1) }
    package static func scaled(_ value: CGFloat) -> CGFloat { value * fontSize / actualSize }
    package static func headingStep(level: Int) -> CGFloat { scaled(level == 1 ? 7 : level == 2 ? 3 : 0) }
    static func font(bold: Bool, italic: Bool, mono: Bool, step: CGFloat = 0) -> UIFont {
        let base = mono ? UIFont.monospacedSystemFont(ofSize:scaled(14),weight:bold ? .bold : .regular) : UIFont.systemFont(ofSize:fontSize+step,weight:bold ? .bold : .regular)
        guard italic, let d=base.fontDescriptor.withSymbolicTraits(base.fontDescriptor.symbolicTraits.union(.traitItalic)) else { return base }
        return UIFont(descriptor:d,size:base.pointSize)
    }
    static func paragraph(headIndent: CGFloat = 0, firstLineHeadIndent: CGFloat = 0, spaceBefore: CGFloat = 0, spaceAfter: CGFloat = 0, lineBreakMode: NSLineBreakMode = .byWordWrapping) -> NSParagraphStyle {
        let p=NSMutableParagraphStyle()
        p.minimumLineHeight=lineHeight;p.maximumLineHeight=lineHeight;p.lineBreakMode=lineBreakMode
        p.tabStops=[];p.defaultTabInterval=advance*4;p.headIndent=headIndent;p.firstLineHeadIndent=firstLineHeadIndent
        // UIKit already applies paragraph spacing before its layout delegate. The shared delegate adds it once.
        p.paragraphSpacingBefore=0;p.paragraphSpacing=spaceAfter
        return p
    }
    static var base: [NSAttributedString.Key:Any] { [.font:font,.foregroundColor:UIColor.label,.paragraphStyle:paragraph()] }
}

#endif
