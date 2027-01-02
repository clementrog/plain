#if canImport(UIKit)
import UIKit

/// The colours of the notes on the iPhone, each asked for by what it is for, as on the Mac: iOS's and a few of
/// Plain's own, or those of the theme chosen in Settings. The themes and what is mixed from them are in ThemeFile.swift.
extension Theme {
    /// Nil is Plain, whose colours are the ones written here.
    package private(set) static var theme:ThemeFile?
    static func use(_ theme:ThemeFile?) { self.theme=theme }

    /// `plain` in Plain, and what `pick` takes from the theme when there is one for this side. Looked up each time
    /// it is drawn, so text styled before a change of theme only needs drawing again.
    static func role(_ plain:UIColor,_ pick:@escaping(ThemeFile.Side)->ThemeFile.Color) -> UIColor {
        UIColor { traits in
            theme?.side(dark:traits.userInterfaceStyle == .dark).map { UIColor(pick($0)) } ?? plain.resolvedColor(with:traits)
        }
    }
    private static func role(light:UIColor,dark:UIColor,_ pick:@escaping(ThemeFile.Side)->ThemeFile.Color) -> UIColor {
        role(UIColor { $0.userInterfaceStyle == .dark ? dark : light },pick)
    }

    // New ones each time: a view that is given the colour it has does not look it up again.
    static var page:UIColor { role(.textBackgroundColor) { $0.page } }
    /// A conflict's box.
    static var box:UIColor { role(.secondarySystemBackground) { $0.code } }
    /// The selection, the caret and the buttons in a note. Nil is iOS's own.
    static var tint:UIColor? { theme == nil ? nil : role(.systemBlue) { $0.rowAccent } }
    /// The row of keys on top of the keyboard, and a key: in Plain, the keyboard's colours over Plain's page.
    static var keyboard:UIColor { role(light:UIColor(red:226/255,green:228/255,blue:232/255,alpha:1),dark:UIColor(red:23/255,green:27/255,blue:35/255,alpha:1)) { $0.keyboard } }
    static var key:UIColor { role(light:.white,dark:UIColor(red:61/255,green:64/255,blue:70/255,alpha:1)) { $0.key } }

    // One `let` each: of two roles in one, the compiler gives the second the first one's closure.
    static let text=role(.label) { $0.text }
    static let label=text
    static let secondary=role(.secondaryLabel) { $0.muted }
    static let dim=role(.tertiaryLabel) { $0.muted }
    static let placeholder=role(.placeholderText) { $0.muted }
    static let link=role(.link) { $0.accent }
    static let boxFill=role(.systemBlue) { $0.accent }
    static let tick=role(.white) { $0.page }
    static let separator=role(.separator) { $0.line }
    static let line=separator
    static let codeBackground=role(.quaternaryLabel) { $0.code }
    static let codeBlockBackground=role(light:UIColor(white:0.96,alpha:1),dark:.white.withAlphaComponent(0.07)) { $0.code }
    static let tableHeaderBackground=codeBlockBackground
    static let plainNoteTint=UIColor { UIColor(red:0.98,green:0.75,blue:0.22,alpha:$0.userInterfaceStyle == .dark ? 0.17 : 0.20) }
    static let noteTint=role(plainNoteTint) { $0.noteTint }
    static let noteMark=role(light:UIColor(red:0.96,green:0.68,blue:0.10,alpha:0.50),dark:UIColor(red:0.98,green:0.76,blue:0.28,alpha:0.55)) { $0.note.at(0.8) }
    static let noteMarkLines=role(light:UIColor(white:1,alpha:0.85),dark:UIColor(white:0.10,alpha:0.55)) { $0.page.at(0.85) }
    /// Under the words of a note on a block.
    static let noteLine=role(light:UIColor(red:0.89,green:0.64,blue:0.23,alpha:0.90),dark:UIColor(red:0.94,green:0.71,blue:0.33,alpha:0.85)) { $0.note.at(0.9) }
}

/// A font of the notes on the iPhone: one of the system's four, or a family a theme asks for.
public struct PhoneFont:Identifiable,Hashable,Sendable {
    let face:Theme.Face
    /// What Settings offers.
    public static let system=[Theme.Face.sans,.mono,.serif,.rounded].map(PhoneFont.init)
    /// As it is stored.
    public var id:String { face.rawValue }
    public var name:String { face.name }
    public func font(size:CGFloat,bold:Bool=false) -> UIFont { Theme.cut(face,size,bold:bold,italic:false).font }
}

/// The font chosen in Settings and that of the theme, by the rule of `FontChoice`.
public struct PhoneFonts {
    private var choice:FontChoice<Theme.Face>
    public init(yours:String,yoursWins:Bool,theme:PhoneTheme) {
        choice=FontChoice(yours:Theme.Face(rawValue:yours),theme:theme.font?.face,yoursWins:yoursWins)
    }
    /// What is kept of it, beside the theme.
    public var yours:String { choice.yours.rawValue }
    public var yoursWins:Bool { choice.yoursWins }
    public var shown:PhoneFont { PhoneFont(face:choice.shown) }
    /// What would be shown with this theme picked.
    public func shown(with theme:PhoneTheme) -> PhoneFont {
        var fonts=self
        fonts.pick(theme)
        return fonts.shown
    }
    public mutating func pick(_ font:PhoneFont) { choice.pick(font.face) }
    public mutating func pick(_ theme:PhoneTheme) { choice.pick(themeWith:theme.font?.face) }
}

/// A look of the iPhone app: Plain's own, a theme file in the app, or one that was added.
public struct PhoneTheme:Identifiable,Equatable,Sendable {
    /// The name of its file without the ending, marked when it is one of yours. "" for Plain's own, which has no file.
    public let id:String
    public let name:String
    let file:ThemeFile?

    public static let plain=PhoneTheme(id:"",name:"Plain",file:nil)
    /// Plain's own, then the themes in the app, in the Mac's order. Read when the list first shows.
    public static let all=[plain]+ThemeFile.all(in:folder).map { PhoneTheme(id:$0.id,name:$0.theme.name,file:$0.theme) }
    private static var folder:URL { Bundle.main.bundleURL.appending(path:"themes") }
    /// The theme of this name, with only its file read. Plain's own when there is none that can be.
    public static func named(_ id:String) -> PhoneTheme {
        let url=OwnThemes.holds(id) ? own.url(of:id) : folder.appending(path:id+".plaintheme")
        guard !id.isEmpty,let data=try? ThemeFile.data(at:url),let file=try? ThemeFile(data) else { return plain }
        return PhoneTheme(id:id,name:file.name,file:file)
    }
    public var author:String? { file?.author }
    /// The font it asks for. Nil without one, and when this iPhone does not have it.
    public var font:PhoneFont? {
        guard let face=file?.font.map(Theme.Face.init(named:)),Theme.has(face) else { return nil }
        return PhoneFont(face:face)
    }

    /// What a colour is for, on the screens around the notes.
    public enum Role:Sendable {
        case page,text,muted,accent,line,note,noteTint,addedTint
        /// Behind what is typed in the search field.
        case fill
        /// A screen of rows, as Settings: the rows, what is behind them, a word to tap on a row, a switch that is on.
        case rows,behindRows,rowAccent,track
    }
    public var isPlain:Bool { file == nil }
    /// This theme's colour for a role: iOS's or Plain's own in Plain, and where the theme has none for light or for dark.
    public func color(_ role:Role) -> UIColor {
        let (plain,pick):(UIColor,(ThemeFile.Side)->ThemeFile.Color)=switch role {
        case .page: (.textBackgroundColor,{ $0.page })
        case .text: (.label,{ $0.text })
        case .muted: (.secondaryLabel,{ $0.muted })
        case .accent: (.systemBlue,{ $0.accent })
        case .line: (.separator,{ $0.line })
        case .note: (UIColor(red:0.96,green:0.68,blue:0.10,alpha:1),{ $0.note })
        case .noteTint: (Theme.plainNoteTint,{ $0.noteTint })
        case .addedTint: (.systemGreen.withAlphaComponent(0.16),{ $0.addedTint })
        case .fill: (.systemGray6,{ $0.code })
        case .rows: (.secondarySystemGroupedBackground,{ $0.rows })
        case .behindRows: (.systemGroupedBackground,{ $0.behindRows })
        case .rowAccent: (.systemBlue,{ $0.rowAccent })
        case .track: (.systemGreen,{ $0.track })
        }
        guard let file else { return plain }
        return UIColor { traits in file.side(dark:traits.userInterfaceStyle == .dark).map { UIColor(pick($0)) } ?? plain.resolvedColor(with:traits) }
    }
}

/// The themes that were added on this iPhone.
extension PhoneTheme {
    public static let yoursFolder=URL.applicationSupportDirectory.appending(path:"Plain/Themes")
    private static let own=OwnThemes(folder:yoursFolder,taken:all.map(\.name))
    public static var yours:[PhoneTheme] { own.all.map { PhoneTheme(id:$0.id,name:$0.theme.name,file:$0.theme) } }
    public var isYours:Bool { OwnThemes.holds(id) }

    /// A theme someone sent, read and not kept yet.
    public struct Arrival {
        fileprivate let read:OwnThemes.Arrival
        /// It takes the place of one of yours.
        public var replaces:Bool { read.replaces != nil }
        public var theme:PhoneTheme { PhoneTheme(id:read.replaces ?? "new",name:read.theme.name,file:read.theme) }
    }
    public static func arrival(_ data:Data) throws -> Arrival { Arrival(read:try own.arrival(data)) }
    /// The file at this place, or as much of it as shows that it is too large for a theme.
    public static func data(at url:URL) throws -> Data { try ThemeFile.data(at:url) }
    /// The file in a link. Nil for a link that is not one to a theme.
    public static func data(in link:URL) -> Data? { ThemeFile.data(in:link) }
    /// Why a file was not added: the theme's name when it could be read, and a sentence.
    public static func problem(_ error:Error) -> (theme:String?,words:String) {
        (error as? ThemeFile.Problem).map { ($0.theme,$0.description) } ?? (nil,error.localizedDescription)
    }
    public static func add(_ arrival:Arrival) throws -> PhoneTheme { named(try own.add(arrival.read)) }
    /// For good: an iPhone has no Trash.
    public func delete() throws { try Self.own.delete(id) }
}

extension PlainPhoneEditor {
    /// The colours of the notes open now and opened later. The text, its place, the selection and undo stay as they are.
    public static func use(_ theme:PhoneTheme) {
        guard theme.file != Theme.theme else { return }
        Theme.use(theme.file)
        TextContent.forEachLive { ($0.view as? PlainPhoneEditor)?.themeChanged() }
    }
}
#endif
