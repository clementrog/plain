import SwiftUI
import UIKit
import PlainKit

/// Light or dark, the theme, and the font of the notes, as chosen in Settings and kept on this iPhone. The font is
/// here because a theme may bring one.
@MainActor
final class Colors: ObservableObject {
    nonisolated static let appearanceKey="Appearance",themeKey="Theme",fontKey="TextFont",fontWinsKey="TextFontWins",monoKey="TextMono"
    enum Appearance:String,CaseIterable {
        /// As the iPhone is.
        case automatic,light,dark
        var title:String { rawValue.capitalized }
        @MainActor var style:UIUserInterfaceStyle {
            switch self {
            case .automatic: Colors.phone
            case .light: .light
            case .dark: .dark
            }
        }
    }
    static let shared=Colors()
    @Published private(set) var theme:PhoneTheme
    @Published private(set) var fonts:PhoneFonts
    @Published var appearance=Appearance.automatic {
        didSet {
            guard appearance != oldValue else { return }
            UserDefaults.standard.set(appearance.rawValue,forKey:Self.appearanceKey)
            for scene in UIApplication.shared.connectedScenes { (scene as? UIWindowScene)?.windows.forEach(dress) }
        }
    }
    private init() {
        let kept=UserDefaults.standard
        _appearance=Published(initialValue:kept.string(forKey:Self.appearanceKey).flatMap(Appearance.init) ?? .automatic)
        let theme=PhoneTheme.named(kept.string(forKey:Self.themeKey) ?? "")
        (self.theme,fonts)=(theme,Self.keptFonts(theme))
        show()
        // Before its first frame, and for the keyboard and the alerts too: each window is light or dark as chosen.
        NotificationCenter.default.addObserver(self,selector:#selector(appeared),name:UIWindow.didBecomeVisibleNotification,object:nil)
    }
    static func keptFonts(_ theme:PhoneTheme) -> PhoneFonts {
        let kept=UserDefaults.standard
        // Sans or Mono was the whole choice before.
        let yours=kept.string(forKey:fontKey) ?? (kept.bool(forKey:monoKey) ? "mono" : "sans")
        return PhoneFonts(yours:yours,yoursWins:kept.bool(forKey:fontWinsKey),theme:theme)
    }
    /// Colors the open note and every screen at once, and gives the notes its font when it has one.
    func choose(_ theme:PhoneTheme) { if theme != self.theme { pick(theme) } }
    private func pick(_ theme:PhoneTheme) {
        UserDefaults.standard.set(theme.id,forKey:Self.themeKey)
        fonts.pick(theme);self.theme=theme
        keepFont();show()
    }
    func choose(_ font:PhoneFont) { fonts.pick(font);keepFont();show() }
    private func keepFont() {
        UserDefaults.standard.set(fonts.yours,forKey:Self.fontKey);UserDefaults.standard.set(fonts.yoursWins,forKey:Self.fontWinsKey)
    }
    private func show() { PlainPhoneEditor.use(theme);PlainPhoneEditor.use(fonts.shown) }
    func add(_ arrival:PhoneTheme.Arrival) throws { pick(try PhoneTheme.add(arrival)) }
    /// Deletes one of yours. With it on, the notes are in Plain again.
    func delete(_ theme:PhoneTheme) throws {
        objectWillChange.send()
        try theme.delete()
        if theme.id == self.theme.id { pick(.plain) }
    }
    @objc private func appeared(_ note:Notification) { (note.object as? UIWindow).map(dress) }
    private func dress(_ window:UIWindow) { window.overrideUserInterfaceStyle=appearance.style }

    /// The iPhone's own light or dark, which a test run says for itself.
    private static var phone:UIUserInterfaceStyle {
        #if DEBUG || PLAIN_TESTING
        if let screen=ProcessInfo.processInfo.environment["PLAIN_TEST_SCREEN"] { return screen == "dark" || screen.hasSuffix("-dark") ? .dark : .light }
        #endif
        return .unspecified
    }
}

// MARK: What a screen asks for

extension EnvironmentValues {
    /// The theme of the screens around the notes.
    @Entry var theme=PhoneTheme.plain
}
extension PhoneTheme {
    subscript(role:Role) -> Color { Color(uiColor:color(role)) }
    /// What iOS draws by itself in Plain, and the theme's color otherwise.
    func style(_ role:Role,or plain:some ShapeStyle) -> AnyShapeStyle { isPlain ? AnyShapeStyle(plain) : AnyShapeStyle(self[role]) }
    /// The words of a row, and those beside, over and under it.
    var words:AnyShapeStyle { style(.text,or:.primary) }
    var quiet:AnyShapeStyle { style(.muted,or:.secondary) }
    /// The words over and under the rows, which iOS makes quiet by itself.
    var aside:AnyShapeStyle { style(.muted,or:.primary) }
    /// The buttons of a bar.
    var bar:Color? { isPlain ? nil : self[.text] }
    /// The buttons of a screen. Given to what is in the screen and no further: iOS's alerts and sheets keep theirs.
    var buttons:Color? { isPlain ? nil : self[.rowAccent] }
}
extension View {
    /// A list of rows, as Settings.
    func themedList(_ title:String) -> some View { modifier(ThemedList(title:title)) }
}
private struct ThemedList: ViewModifier {
    @Environment(\.theme) private var theme
    let title:String
    func body(content:Content) -> some View {
        content.tint(theme.buttons).scrollContentBackground(theme.isPlain ? .automatic : .hidden).background { if !theme.isPlain { theme[.behindRows].ignoresSafeArea() } }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar { if !theme.isPlain { ThemedTitle(title:title) } }
    }
}
/// A bar writes its title in iOS's black or white: here it is in the theme's.
struct ThemedTitle: ToolbarContent {
    @Environment(\.theme) private var theme
    let title:String
    var body:some ToolbarContent {
        ToolbarItem(placement:.principal) { Text(title).font(.headline).foregroundStyle(theme.words).accessibilityAddTraits(.isHeader) }
    }
}
/// The rows of a list of Settings: theirs are iOS's own in Plain.
struct ThemedRows<Rows:View>: View {
    @Environment(\.theme) private var theme
    @ViewBuilder let rows:Rows
    var body:some View {
        Group { rows }.listRowBackground(theme.isPlain ? nil : theme[.rows]).listRowSeparatorTint(theme.isPlain ? nil : theme[.line])
    }
}

// MARK: The group Colors

struct AppearancePicker: View {
    @ObservedObject private var colors=Colors.shared
    @Environment(\.theme) private var theme
    let large:Bool
    var body:some View {
        let title=Text("Appearance").foregroundStyle(theme.words)
        if large {
            Picker(selection:$colors.appearance) { ForEach(Colors.Appearance.allCases,id:\.self) { Text($0.title) } } label: { title }
                .pickerStyle(.menu).tint(theme.isPlain ? .secondary : theme[.muted])
        } else { LabeledContent { Segments(chosen:$colors.appearance).fixedSize() } label: { title } }
    }
    /// Each as wide as its word. SwiftUI makes them all as wide as "Automatic", and they do not fit beside the title.
    private struct Segments: UIViewRepresentable {
        @Binding var chosen:Colors.Appearance
        func makeCoordinator() -> Coordinator { Coordinator() }
        func makeUIView(context:Context) -> UISegmentedControl {
            let view=UISegmentedControl(items:Colors.Appearance.allCases.map(\.title))
            view.apportionsSegmentWidthsByContent=true;view.accessibilityLabel="Appearance"
            view.addTarget(context.coordinator,action:#selector(Coordinator.chose),for:.valueChanged)
            return view
        }
        func updateUIView(_ view:UISegmentedControl,context:Context) {
            context.coordinator.choose={ chosen=$0 }
            view.selectedSegmentIndex=Colors.Appearance.allCases.firstIndex(of:chosen) ?? 0
        }
        @MainActor final class Coordinator:NSObject {
            var choose:(Colors.Appearance)->Void={ _ in }
            @objc func chose(_ view:UISegmentedControl) { choose(Colors.Appearance.allCases[view.selectedSegmentIndex]) }
        }
    }
}

// MARK: The Theme page

struct ThemeScreen: View {
    @ObservedObject private var colors=Colors.shared
    @Environment(\.theme) private var theme
    @Environment(\.openURL) private var openURL
    @State private var picking=false
    var body:some View {
        List {
            ThemedRows {
                Section { ThemeSampleRow(font:colors.fonts.shown) }
                Section {
                    ForEach(PhoneTheme.all+PhoneTheme.yours) { theme in
                        ChoiceRow(chosen:theme.id == colors.theme.id) { colors.choose(theme) } label: {
                            HStack(spacing:14) {
                                ThemeSwatch(theme:theme).accessibilityHidden(true)
                                Text(theme.name).foregroundStyle(self.theme.words)
                            }
                        }
                        .listRowInsets(EdgeInsets(top:9,leading:16,bottom:9,trailing:16))
                        .swipeActions { if theme.isYours { Button("Delete",role:.destructive) { try? colors.delete(theme) }.tint(.red) } }
                    }
                }
                Section {
                    Button("Browse Themes") { openURL(URL(string:"https://plainmac.com/themes")!) }
                    Button("Add from Files") { picking=true }
                }
            }
        }
        .themedList("Theme")
        .fileImporter(isPresented:$picking,allowedContentTypes:[.plainTheme]) { picked in
            if let url=try? picked.get() { AddTheme.receive(IncomingFile(url:url,inPlace:true)) }
        }
    }
}

/// A row to choose by a tap, with a check when it is the one chosen.
private struct ChoiceRow<Label:View>: View {
    @Environment(\.theme) private var theme
    let chosen:Bool
    let choose:()->Void
    @ViewBuilder let label:Label
    var body:some View {
        Button(action:choose) {
            HStack(spacing:14) {
                label
                Spacer(minLength:0)
                if chosen { Image(systemName:"checkmark").fontWeight(.semibold).foregroundStyle(theme[.rowAccent]).accessibilityHidden(true) }
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

// MARK: The Font page

struct FontScreen: View {
    @ObservedObject private var colors=Colors.shared
    var body:some View {
        let shown=colors.fonts.shown
        List {
            ThemedRows {
                // The theme's own comes last, while it is what the notes are in.
                ForEach(PhoneFont.system+(PhoneFont.system.contains(shown) ? [] : [shown])) { font in
                    ChoiceRow(chosen:font == shown) { colors.choose(font) } label: { FontName(font:font) }
                }
            }
        }
        .themedList("Font")
    }
}
/// The name of a font, in that font.
struct FontName: View {
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var phoneSize
    let font:PhoneFont
    var quiet=false
    var body:some View {
        let size=PlainPhoneEditor.phoneTextSize(UITraitCollection(preferredContentSizeCategory:UIContentSizeCategory(phoneSize)))
        Text(font.name).font(Font(font.font(size:size))).foregroundStyle(quiet ? theme.quiet : theme.words)
    }
}

/// The theme's page in light and in dark, with "Aa" in its text's color and font over a bar in its links'.
private struct ThemeSwatch: View {
    let theme:PhoneTheme
    var body:some View {
        HStack(spacing:0) { half(.light);half(.dark) }
            .frame(width:76,height:46).clipShape(.rect(cornerRadius:11))
            .overlay { RoundedRectangle(cornerRadius:11).strokeBorder(Color(red:0.5,green:0.5,blue:0.5,opacity:0.3),lineWidth:0.5) }
    }
    private func half(_ scheme:ColorScheme) -> some View {
        VStack(spacing:3) {
            Text("Aa").font(theme.font.map { Font($0.font(size:16,bold:true)) } ?? .system(size:16,weight:.semibold)).foregroundStyle(theme[.text])
            Capsule().fill(theme[.accent]).frame(width:20,height:3)
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity).background(theme[.page])
        // Each half has its own colors, whichever the iPhone is.
        .environment(\.colorScheme,scheme)
    }
}

/// The sample of the Theme page, in the font and size of the notes.
private struct ThemeSampleRow: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var scheme
    let font:PhoneFont
    /// The note is on its own page: with an edge where the rows are of another color.
    private var edge:Color {
        let traits=UITraitCollection(userInterfaceStyle:scheme == .dark ? .dark : .light)
        return theme.color(.page).resolvedColor(with:traits) == theme.color(.rows).resolvedColor(with:traits) ? .clear : theme[.line]
    }
    var body:some View {
        ThemeSample(font:font,points:PlainPhoneEditor.textFont().pointSize,gap:11)
            .accessibilityElement(children:.ignore).accessibilityLabel("A note in "+theme.name).accessibilityIdentifier("ThemeSample")
            .listRowInsets(EdgeInsets(top:20,leading:22,bottom:22,trailing:22))
            .listRowBackground(theme[.page].overlay { RoundedRectangle(cornerRadius:26).strokeBorder(edge,lineWidth:1) })
    }
}

/// A short note as the theme draws it.
struct ThemeSample: View {
    @Environment(\.theme) private var theme
    let font:PhoneFont
    let points:CGFloat
    /// From one line of it to the next, beside what is in the line.
    let gap:CGFloat
    private var text:UIFont { font.font(size:points) }
    /// As drawn for the notes' text at 17 points.
    private var size:CGFloat { points/17 }
    /// What a line of a note is higher than its letters, half above them and half under.
    private var leading:CGFloat { max(0,26*size-text.lineHeight) }
    var body:some View {
        VStack(alignment:.leading,spacing:gap) {
            Text(theme.name).font(Font(font.font(size:41*size,bold:true))).tracking(-0.82*size).lineLimit(1).minimumScaleFactor(0.5)
            Text("\(Text("Last year’s road").foregroundStyle(theme[.accent]).underline()) again, by the water.").padding(.vertical,leading/2).padding(.bottom,5)
            task(Text("Pay the rent").foregroundStyle(theme[.muted]),done:true)
            task(Text("Buy bread\(Text(" ").kerning(5))\(Text("and figs").customAttribute(Tint(color:theme[.addedTint])))"))
            task(Text("\(Text("Call Rosa").customAttribute(Tint(color:theme[.noteTint])))   \(Text(Image(systemName:"bubble.left.fill")).foregroundStyle(theme[.note]))").padding(.leading,5))
        }
        .foregroundStyle(theme.words).font(Font(text)).lineSpacing(leading).textRenderer(Tinted())
        .fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading)
    }
    private func task(_ words:some View,done:Bool=false) -> some View {
        HStack(alignment:.firstTextBaseline,spacing:11) {
            ZStack {
                if done {
                    RoundedRectangle(cornerRadius:5*size).fill(theme[.accent])
                    Image(systemName:"checkmark").font(.system(size:10*size,weight:.bold)).foregroundStyle(theme.style(.page,or:.white))
                } else { RoundedRectangle(cornerRadius:5*size).strokeBorder(theme[.muted],lineWidth:1.5) }
            }.frame(width:17*size,height:17*size).alignmentGuide(.firstTextBaseline) { $0[.bottom]-2*size }
            words
        }.padding(.vertical,leading/2)
    }
    private struct Tint:TextAttribute { let color:Color }
    /// Draws what is new, and what a note is about, on its tint.
    private struct Tinted:TextRenderer {
        func draw(layout:Text.Layout,in context:inout GraphicsContext) {
            for line in layout { for run in line {
                if let tint=run[Tint.self] { context.fill(Path(roundedRect:run.typographicBounds.rect.insetBy(dx:-5,dy:-2),cornerRadius:5),with:.color(tint.color)) }
                context.draw(run)
            } }
        }
        var displayPadding:EdgeInsets { EdgeInsets(top:3,leading:5,bottom:3,trailing:5) }
    }
}
