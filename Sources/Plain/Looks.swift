import AppKit
import PlainKit

/// View > Appearance: as the Mac is, or always light or dark, for every window of Plain. View > Theme: the colours
/// of the tabs, Plain's own, those of a file in `themes`, or those of one of yours. Each applies to every tab at once
/// and is remembered across launches. A check run starts as the Mac is, in Plain's own colours, and remembers nothing. A page in a
/// terminal's pane takes neither: it keeps the terminal's.
@MainActor
enum Looks {
    nonisolated static let appearanceKey = "PlainAppearance", themeKey = "PlainTheme"

    enum Appearance: String, CaseIterable {
        case automatic, light, dark
        var title: String { rawValue.capitalized }
        fileprivate var look: NSAppearance? {
            self == .automatic ? nil : NSAppearance(named: self == .dark ? .darkAqua : .aqua)
        }
    }

    private(set) static var appearance = Appearance.automatic
    /// The name of the theme's file without its ending, with a mark when it is one of yours. "" for Plain's own colours.
    private(set) static var theme = ""

    typealias Listed = (id: String, name: String, file: ThemeFile?)
    /// Plain's own, which has no file, then the themes in the app.
    private static let shipped: [Listed] = [("", "Plain", nil)] + ThemeFile.all(in: folder).map { ($0.id, $0.theme.name, $0.theme) }
    nonisolated static var folder: URL { (Bundle.main.resourceURL ?? Bundle.main.bundleURL).appendingPathComponent("themes") }

    /// Those, then yours. Read when a list of them first shows, never at launch.
    private(set) static var themes = listed()
    private static func listed() -> [Listed] { shipped + own.all.map { ($0.id, $0.theme.name, $0.theme) } }

    static var own: OwnThemes { OwnThemes(folder: ownFolder, taken: shipped.map(\.name)) }
    /// `PLAIN_THEMES` is for the checks. A check run that sets none uses a temp folder, removed at exit.
    nonisolated static let ownFolder: URL = {
        if let path = ProcessInfo.processInfo.environment["PLAIN_THEMES"], !path.isEmpty { return URL(fileURLWithPath: path) }
        if Checks.running {
            atexit { try? FileManager.default.removeItem(at: Looks.ownFolder) }
            return FileManager.default.temporaryDirectory.appendingPathComponent("plain-themes-\(getpid())")
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent(Bundle.main.infoDictionary?["CFBundleName"] as? String ?? "Plain").appendingPathComponent("Themes")
    }()

    /// Reads yours again, as Settings comes to the front and as View > Theme opens: a file can change outside Plain.
    /// The one that is on is drawn as its file is now. When it is gone, Plain's own colours are.
    static func readOwn() {
        themes = listed()
        guard OwnThemes.holds(theme) else { return }
        let file = themes.first { $0.id == theme }?.file
        if file != PlainEditorView.theme { show(file == nil ? "" : theme, picked: false) }
    }

    static func choose(_ new: Appearance) {
        guard new != appearance else { return }
        appearance = new
        NSApp.appearance = new.look
        if !Checks.running { store(in: .standard) }
        SettingsWindow.lookChanged()
    }

    /// Draws every open tab in the colours of this theme. Nothing is laid out again: the text, the place, the
    /// selection and undo stay, unless the theme has a font. A file that cannot be read leaves Plain's own colours.
    static func choose(theme id: String) { if id != theme { show(id, picked: true) } }

    /// One of yours that was just written is listed, and drawn even when it was on already.
    static func take(_ id: String, picked: Bool = true) {
        themes = listed()
        show(id, picked: picked)
    }

    private static func show(_ id: String, picked: Bool) {
        theme = use(id) ? id : ""
        Fonts.themeChanged(picked: picked)
        for case let document as Document in NSDocumentController.shared.documents { document.editorController?.themeChanged() }
        if !Checks.running { store(in: .standard) }
        SettingsWindow.lookChanged()
    }

    private static func use(_ id: String) -> Bool {
        var found: ThemeFile?
        if !id.isEmpty {
            do {
                found = try ThemeFile(ThemeFile.data(at: url(of: id)))
            } catch {
                NSLog("Plain: the theme %@ is left out. %@", id, (error as? ThemeFile.Problem)?.description ?? error.localizedDescription)
            }
        }
        PlainEditorView.theme = found
        return found != nil
    }

    static func url(of id: String) -> URL { OwnThemes.holds(id) ? own.url(of: id) : folder.appendingPathComponent(id + ".plaintheme") }

    static func store(in defaults: UserDefaults) {
        defaults.set(appearance.rawValue, forKey: appearanceKey)
        defaults.set(theme, forKey: themeKey)
    }

    /// What an earlier launch stored, before any tab opens. Only the file of the theme chosen is read.
    static func restore(from defaults: UserDefaults) {
        appearance = defaults.string(forKey: appearanceKey).flatMap(Appearance.init) ?? .automatic
        if appearance != .automatic { NSApp.appearance = appearance.look }
        let id = defaults.string(forKey: themeKey) ?? ""
        theme = use(id) ? id : ""
    }
}
