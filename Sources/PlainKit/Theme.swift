#if os(macOS)
import AppKit

/// One size for the text (View > Bigger and Smaller), steps larger for level 1 to 3 headings, one line
/// height, and a font: one of the system's four or a family of the Mac. The colours are the system's and a few of Plain's own, for light
/// and for dark, or those of the theme chosen in View > Theme: each is asked for here by what it is for.
package enum Theme {
    /// The font the text is drawn in: System Mono where the family asked for is not on this Mac.
    package private(set) static var face: Face = .mono
    /// The text is in the mono font too: each of its characters takes one cell.
    package private(set) static var isMono = true

    /// A font that is not the system's: its letters may be drawn past their own place.
    static var reachesOut: Bool {
        if case .family = face { return true }
        return false
    }

    /// Changes the font of the text for what is styled from now on. `Fonts.choose` changes the open tabs.
    package static func use(_ face: Face) {
        guard face != self.face else { return }
        self.face = face
        measure()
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

    /// A font at the size of the text, and its bold and its italic, each made when it is first drawn.
    private final class Cuts {
        /// `added`: what makes up for a bold or an italic the family does not have.
        typealias Cut = (font: NSFont, added: [NSAttributedString.Key: Any])

        let regular: NSFont
        /// One character of it takes one cell, so its bold and its italic may not be wider.
        private let isMono: Bool
        private let heavy: NSFont?

        init(_ regular: NSFont, heavy: NSFont? = nil, isMono: Bool) {
            (self.regular, self.heavy, self.isMono) = (regular, heavy, isMono)
        }

        private lazy var bold: Cut = heavy.map { ($0, [:]) } ?? cut(of: (regular, [:]), .boldFontMask, or: [.strokeWidth: -4])
        private lazy var italic = cut(of: (regular, [:]), .italicFontMask, or: [.obliqueness: 0.2])
        private lazy var boldItalic = cut(of: bold, .italicFontMask, or: [.obliqueness: 0.2])

        private func cut(of cut: Cut, _ trait: NSFontTraitMask, or added: [NSAttributedString.Key: Any]) -> Cut {
            let manager = NSFontManager.shared, made = manager.convert(cut.font, toHaveTrait: trait)
            // A family may have an italic and no bold one: the bold is not given up for it.
            let wanted = manager.traits(of: cut.font).intersection(.boldFontMask).union(trait)
            guard made != cut.font, manager.traits(of: made).isSuperset(of: wanted),
                  !isMono || abs(Theme.width(of: made) - Theme.width(of: regular)) < 0.01 else {
                return (cut.font, cut.added.merging(added) { $1 })
            }
            return (made, cut.added)
        }

        func cut(bold: Bool, italic: Bool) -> Cut {
            bold ? (italic ? boldItalic : self.bold) : (italic ? self.italic : (regular, [:]))
        }
    }

    /// One of the system's four.
    private static func system(_ face: Face, _ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        if face == .mono { return NSFont.monospacedSystemFont(ofSize: size, weight: weight) }
        let sans = NSFont.systemFont(ofSize: size, weight: weight)
        guard face != .sans, let design = sans.fontDescriptor.withDesign(face == .serif ? .serif : .rounded) else { return sans }
        return NSFont(descriptor: design, size: size) ?? sans
    }

    private static func cuts(_ face: Face) -> Cuts {
        Cuts(system(face, fontSize), heavy: system(face, fontSize, .bold), isMono: face == .mono)
    }

    /// Code and the like, and the text when it is not in that font too.
    private static var cells = cuts(.mono)
    private static var words: Cuts?

    package static var mono: NSFont { cells.regular }
    /// The font of plain text.
    package static var font: NSFont { (words ?? cells).regular }

    /// The fonts and what is measured from them, for the font and the size now. Once per change of one, never
    /// during layout.
    private static func measure() {
        var family: NSFont?
        if case .family(let name) = face {
            family = NSFont(descriptor: NSFontDescriptor(fontAttributes: [.family: name]), size: fontSize)
            if family == nil { face = .mono }
        }
        isMono = family.map(isMonospaced) ?? (face == .mono)
        cells = isMono ? family.map { Cuts($0, isMono: true) } ?? cuts(.mono) : cuts(.mono)
        words = isMono ? nil : family.map { Cuts($0, isMono: false) } ?? cuts(face)
        lineHeight = scaled(20)
        advance = width(of: mono)
        measuredColumn = nil
        baseline = measureBaseline()
        headingSpace = [0, 8, 12, 16].map(scaled)
        tableRowPadding = scaled(5)
        codeInset = scaled(12)
        itemSpace = scaled(4)
        plainParagraph = paragraph()
    }

    static func font(bold: Bool, italic: Bool, mono: Bool, step: CGFloat = 0) -> NSFont {
        let font = (mono ? cells : words ?? cells).cut(bold: bold, italic: italic).font
        guard step > 0 else { return font }
        return NSFont(descriptor: font.fontDescriptor, size: fontSize + step) ?? font
    }

    /// What is drawn with that font where the family has no bold or no italic: a thicker line, a slant. Neither
    /// takes more room.
    static func added(bold: Bool, italic: Bool, mono: Bool) -> [NSAttributedString.Key: Any] {
        (mono ? cells : words ?? cells).cut(bold: bold, italic: italic).added
    }

    /// The font of the text at the size of a list or a panel, where a mono font, which is wider, is smaller.
    package static func font(size: CGFloat, mono: CGFloat) -> NSFont {
        guard case .family = face else { return system(face, isMono ? mono : size) }
        return NSFont(descriptor: font.fontDescriptor, size: isMono ? mono : size) ?? font
    }

    /// How much larger than the text a heading is drawn, by level: a ladder for levels 1 to 3,
    /// the others the size of the text. Their line is that much taller, the room added above the text.
    /// At 13: 21, 17 and 15 for levels 1 to 3, levels 4 to 6 the size of the text, bold.
    package static func headingStep(level: Int) -> CGFloat { level <= 1 ? scaled(8) : level == 2 ? scaled(4) : level == 3 ? scaled(2) : 0 }

    /// The widest a line of text gets: about 80 characters of the font of the text. A wider window
    /// centres a column this wide, with even margins; a narrower one uses its whole width.
    static let columnCharacters: CGFloat = 80
    package static var columnWidth: CGFloat {
        if let measuredColumn { return measuredColumn }
        let width = (columnCharacters * (isMono ? advance : averageWidth(of: font))).rounded()
        measuredColumn = width
        return width
    }
    /// The mono font: 80 cells. Any other: 80 of its average character, measured on a sentence.
    private static var measuredColumn: CGFloat?
    private static func averageWidth(of font: NSFont) -> CGFloat {
        let sentence = "The quick brown fox jumps over the lazy dog, and reads a line of plain prose."
        return (sentence as NSString).size(withAttributes: [.font: font]).width / CGFloat(sentence.count)
    }

    /// Width of one character cell of the mono font. The characters before the text of a list item
    /// or a quote, and the pipes of a table, are in that font whatever the text is in: wrap indents and table
    /// edges are counted in these cells.
    package private(set) static var advance = width(of: mono)
    private static func width(of font: NSFont) -> CGFloat { ("m" as NSString).size(withAttributes: [.font: font]).width }

    /// Distance from the top of a line to its baseline, centring System Mono in the scaled line height. The
    /// same in every font: a line may hold two, and a family's own ascender can be anything.
    private(set) static var baseline = measureBaseline()
    private static func measureBaseline() -> CGFloat {
        let mono = system(.mono, fontSize), natural = mono.ascender - mono.descender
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
        [.font: font, .foregroundColor: text, .paragraphStyle: plainParagraph]
    }

    // MARK: Colours

    /// The theme chosen in View > Theme. Nil is Plain, whose colours are the ones written in the code.
    package private(set) static var theme: ThemeFile?

    /// What is drawn from now on has the colours of this theme. `PlainEditorView` and `Looks` draw again what is open.
    package static func use(_ theme: ThemeFile?) { self.theme = theme }

    package static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    /// The theme's colours for this appearance. Nil where Plain's own are drawn: with no theme, with one that
    /// has no colours for this side, and in a terminal's pane, which keeps the terminal's.
    package static func side(for appearance: NSAppearance) -> ThemeFile.Side? { side(dark: isDark(appearance)) }
    package static func side(dark: Bool) -> ThemeFile.Side? { inPane ? nil : theme?.side(dark: dark) }

    /// A colour by what it is for: `plain` in Plain, and what `pick` takes from the theme's colours when there is
    /// one. It is looked up each time it is drawn, so text styled before a change of theme only needs drawing again.
    package static func role(_ plain: NSColor, _ pick: @escaping (ThemeFile.Side) -> ThemeFile.Color) -> NSColor {
        NSColor(name: nil) { side(for: $0).map { NSColor(pick($0)) } ?? plain }
    }
    package static func role(light: NSColor, dark: NSColor, _ pick: @escaping (ThemeFile.Side) -> ThemeFile.Color) -> NSColor {
        NSColor(name: nil) { appearance in
            side(for: appearance).map { NSColor(pick($0)) } ?? (isDark(appearance) ? dark : light)
        }
    }

    /// The same for a view that knows which side it draws.
    package static func pick(dark: Bool, _ light: NSColor, _ night: NSColor, _ themed: (ThemeFile.Side) -> ThemeFile.Color) -> NSColor {
        side(dark: dark).map { NSColor(themed($0)) } ?? (dark ? night : light)
    }

    /// The same for what AppKit draws in its own way when the colour is the system's (the page behind a text
    /// view, a label on a popover's material): in Plain it is the system's colour itself. Set again on a change of theme.
    package static func own(_ plain: NSColor, _ themed: NSColor) -> NSColor { theme == nil || inPane ? plain : themed }

    private static let themedPage = role(.textBackgroundColor) { $0.page }
    package static var page: NSColor { own(.textBackgroundColor, themedPage) }
    /// The text, and the words on a card or a panel.
    package static let text = role(.textColor) { $0.text }
    package static let label = role(.labelColor) { $0.text }
    /// The face of a card, a list or a panel over the page.
    package static let panel = role(.windowBackgroundColor) { $0.panel }
    /// A done task, a bullet, the outline of a box.
    package static let secondary = role(.secondaryLabelColor) { $0.muted }
    /// The markers of the caret's line, and front matter.
    package static let dim = role(.tertiaryLabelColor) { $0.muted }
    package static let link = role(.linkColor) { $0.accent }
    /// The caret in a field of Plain's own: a note's, and that of ⌘K.
    static let caret = role(.textInsertionPointColor) { $0.accent }
    /// A ticked box and its tick.
    package static let boxFill = role(.controlAccentColor) { $0.accent }
    package static let tick = role(.white) { $0.page }
    /// Behind inline code, and across the lines of a code block.
    package static let codeBackground = role(.quaternaryLabelColor) { $0.code }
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
    static let separator = role(.separatorColor) { $0.line }
    private static let blockFill = role(.quinaryLabel) { $0.code }
    package static var codeBlockBackground: NSColor { inPane ? paneFill : blockFill }
    static var tableHeaderBackground: NSColor { inPane ? paneHeader : codeBlockBackground }
    package static var line: NSColor { inPane ? paneLine : separator }
    /// The language of a code block, and its copy button.
    static var fenceLabel: NSColor { inPane ? paneLabel : dim }
    static var copyIcon: NSColor { inPane ? paneLabel : secondary }
    /// How far the text of a code block starts in from the left of its band.
    package private(set) static var codeInset: CGFloat = 12

    package static let textInset = NSSize(width: 16, height: 14)
    package static let defaultWindowSize = NSSize(width: 860, height: 1000)
}

extension NSColor {
    package convenience init(_ color: ThemeFile.Color) {
        self.init(srgbRed: color.red, green: color.green, blue: color.blue, alpha: color.alpha)
    }
}

#else
import UIKit

package enum Theme {
    /// The font of the text, chosen in Settings or by the theme.
    package private(set) static var face: Face = .sans
    /// The text is in the mono font too, as on the Mac: System Mono, or the family when it is a monospaced one.
    package private(set) static var isMono = false
    package static let actualSize: CGFloat = 17
    package private(set) static var fontSize: CGFloat = actualSize
    /// The size chosen in Settings. Nil follows the iPhone's own text size.
    private static var chosenSize: CGFloat?
    package static func use(traits:UITraitCollection) { use(size:chosenSize ?? phoneSize(traits)) }
    package static func phoneSize(_ traits:UITraitCollection) -> CGFloat { UIFontMetrics(forTextStyle:.body).scaledValue(for:actualSize,compatibleWith:traits) }
    private static func use(size:CGFloat) {
        guard size != fontSize else { return }
        fontSize=size
        measure()
    }
    /// The size Settings chose, for what is styled from now on. False when nothing is different.
    static func use(size:CGFloat?,traits:UITraitCollection) -> Bool {
        let before=fontSize
        chosenSize=size
        use(traits:traits)
        return before != fontSize
    }
    /// The font of what is styled from now on. False when it is the one already.
    static func use(_ face:Face) -> Bool {
        guard face != self.face else { return false }
        self.face=face
        if case .family=face { isMono=isMonospaced(cut(face,fontSize,bold:false,italic:false).font) } else { isMono=face == .mono }
        measure()
        return true
    }
    private static func measure() { mono=monoFont();advance=measureAdvance();Style.forgetAttributes() }
    /// This iPhone has it, and it has letters: a theme may ask for a font of signs.
    static func has(_ face:Face) -> Bool {
        guard case .family(let name)=face else { return true }
        guard UIFont.familyNames.contains(name) else { return false }
        let letters=Array("AZaz".utf16)
        var glyphs=[CGGlyph](repeating:0,count:letters.count)
        return CTFontGetGlyphsForCharacters(cut(face,fontSize,bold:false,italic:false).font as CTFont,letters,&glyphs,letters.count)
    }
    package static var lineHeight: CGFloat { scaled(26) }
    package private(set) static var mono=monoFont()
    private static func monoFont() -> UIFont { font(bold:false,italic:false,mono:true) }
    package static var font: UIFont { font(bold:false,italic:false,mono:false) }
    package private(set) static var advance=measureAdvance()
    private static func measureAdvance() -> CGFloat { ("m" as NSString).size(withAttributes:[.font:mono]).width }
    static var baseline: CGFloat { scaled(20) }
    static var headingSpace: [CGFloat] { [0,24,32,0].map(scaled) }
    package static var tableRowPadding: CGFloat { scaled(8) }
    package static var itemSpace: CGFloat { scaled(6) }
    package static var codeInset: CGFloat { scaled(12) }
    package static let textInset = CGSize(width:20,height:14)
    static let columnWidth: CGFloat = 10000
    package static func scaled(_ value: CGFloat) -> CGFloat { value * fontSize / actualSize }
    package static func headingStep(level: Int) -> CGFloat { scaled(level == 1 ? 7 : level == 2 ? 3 : 0) }
    static func font(bold: Bool, italic: Bool, mono: Bool, step: CGFloat = 0) -> UIFont {
        cut(mono && !isMono ? .mono : face,mono ? scaled(14) : fontSize+step,bold:bold,italic:italic).font
    }
    /// What is drawn with that font where the family has no bold or no italic, as on the Mac.
    static func added(bold: Bool, italic: Bool, mono: Bool) -> [NSAttributedString.Key:Any] {
        cut(mono && !isMono ? .mono : face,fontSize,bold:bold,italic:italic).added
    }
    /// The text of a table is smaller than that of the note.
    static func tableFont(bold: Bool, italic: Bool) -> UIFont { cut(face,scaled(isMono ? 14 : 15),bold:bold,italic:italic).font }
    /// A font, and what makes up for a bold or an italic it does not have: a thicker line, a slant.
    static func cut(_ face:Face,_ size:CGFloat,bold:Bool,italic:Bool) -> (font:UIFont,added:[NSAttributedString.Key:Any]) {
        var font:UIFont,added:[NSAttributedString.Key:Any]=[:]
        func add(_ trait:UIFontDescriptor.SymbolicTraits,or other:[NSAttributedString.Key:Any]) {
            let wanted=font.fontDescriptor.symbolicTraits.intersection(.traitBold).union(trait)
            if let descriptor=font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(trait)) {
                let made=UIFont(descriptor:descriptor,size:size)
                if made.familyName == font.familyName,made.fontDescriptor.symbolicTraits.isSuperset(of:wanted) { font=made;return }
            }
            added.merge(other) { $1 }
        }
        let weight:UIFont.Weight=bold ? .bold : .regular
        switch face {
        case .mono: font=UIFont.monospacedSystemFont(ofSize:size,weight:weight)
        case .sans: font=UIFont.systemFont(ofSize:size,weight:weight)
        case .serif,.rounded:
            font=UIFont.systemFont(ofSize:size,weight:weight)
            if let descriptor=font.fontDescriptor.withDesign(face == .serif ? .serif : .rounded) { font=UIFont(descriptor:descriptor,size:size) }
        case .family(let name):
            font=UIFont(descriptor:UIFontDescriptor(fontAttributes:[.family:name]),size:size)
            if bold { add(.traitBold,or:[.strokeWidth:-4]) }
        }
        if italic { add(.traitItalic,or:[.obliqueness:0.2]) }
        return (font,added)
    }
    static func paragraph(headIndent: CGFloat = 0, firstLineHeadIndent: CGFloat = 0, spaceBefore: CGFloat = 0, spaceAfter: CGFloat = 0, lineBreakMode: NSLineBreakMode = .byWordWrapping) -> NSParagraphStyle {
        let p=NSMutableParagraphStyle()
        p.minimumLineHeight=lineHeight;p.maximumLineHeight=lineHeight;p.lineBreakMode=lineBreakMode
        p.tabStops=[];p.defaultTabInterval=advance*4;p.headIndent=headIndent;p.firstLineHeadIndent=firstLineHeadIndent
        // UIKit already applies paragraph spacing before its layout delegate. The shared delegate adds it once.
        p.paragraphSpacingBefore=0;p.paragraphSpacing=spaceAfter
        return p
    }
    static var base: [NSAttributedString.Key:Any] { [.font:font,.foregroundColor:text,.paragraphStyle:paragraph()] }
}

/// The text of every note on the iPhone, as chosen in its Settings. Its colours, and the fonts to choose from, are in PhoneTheme.swift.
extension PlainPhoneEditor {
    /// The sizes Settings offers, in points. 17 is the size of the iPhone's text as it comes.
    public static let textSizes:ClosedRange<CGFloat> = 12...28
    /// The size of the iPhone's own text.
    public static func phoneTextSize(_ traits:UITraitCollection) -> CGFloat { Theme.phoneSize(traits) }
    /// The size of the notes open now and opened later. A nil size follows the iPhone's.
    public static func useText(size:CGFloat?,traits:UITraitCollection) { change { Theme.use(size:size,traits:traits) } }
    /// The font of the notes open now and opened later.
    public static func use(_ font:PhoneFont) { change { Theme.use(font.face) } }
    /// Only attributes change: no text, no undo step, and what is at the top of the screen stays there.
    private static func change(_ use:()->Bool) {
        var editors:[PlainPhoneEditor]=[]
        TextContent.forEachLive { if let editor=$0.view as? PlainPhoneEditor { editors.append(editor) } }
        var changed=false
        // The top of each note's screen is found while the text is still as it was.
        func change(_ rest:ArraySlice<PlainPhoneEditor>) {
            guard let editor=rest.first else { changed=use();return }
            editor.keepingTop(ofText:true) { change(rest.dropFirst());if changed { editor.textLooksChanged() } }
        }
        change(editors[...])
    }
    /// The fonts of a note, for the sample in Settings.
    public static func textFont(bold:Bool=false,title:Bool=false) -> UIFont { Theme.font(bold:bold,italic:false,mono:false,step:title ? Theme.headingStep(level:1) : 0) }
    /// From one line of a note to the next.
    public static var textLineHeight:CGFloat { Theme.lineHeight }
}

#endif
