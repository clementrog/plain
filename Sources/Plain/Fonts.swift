import AppKit
import PlainKit

/// View > Font: the font of the text, one of the system's four or a family of the Mac, and View > Bigger,
/// Smaller and Actual Size: its size. Each applies to every tab at once and is remembered across launches. A theme
/// may have a font of its own, see `FontChoice`. A check run starts in System Mono at 13 pt and remembers nothing.
enum Fonts {
    static let key = "PlainFont", overThemeKey = "PlainFontOverTheme"
    static let sizeKey = "PlainFontSize"
    /// View > Show Contents: the contents card over the text.
    static let contentsKey = "PlainShowContents"

    /// The system's four, in the order they are listed.
    static let system: [Theme.Face] = [.sans, .mono, .serif, .rounded]

    private(set) static var choice = FontChoice(yours: Theme.Face.mono)

    /// What an earlier launch stored, once the theme is known.
    static func restore(from defaults: UserDefaults) {
        choice = FontChoice(yours: stored(in: defaults), theme: face(named: Theme.theme?.font), yoursWins: defaults.bool(forKey: overThemeKey))
        Theme.use(choice.shown)
    }

    /// The font a theme names, as the Font menu has it. Nil when this Mac does not have it.
    static func face(named name: String?) -> Theme.Face? {
        guard let name else { return nil }
        if let face = system.first(where: { $0.name == name }) { return face }
        guard !name.hasPrefix("."), let font = NSFont(descriptor: NSFontDescriptor(fontAttributes: [.family: name]), size: Theme.actualSize),
              FontFamilies.writesLatin(font) else { return nil }
        return .family(font.familyName ?? name)
    }

    /// Your choice stored by an earlier launch, System Mono if there is none. A family that is no longer on the
    /// Mac stays the choice, for when it comes back: `Theme` draws System Mono meanwhile.
    static func stored(in defaults: UserDefaults) -> Theme.Face {
        defaults.string(forKey: key).map(Theme.Face.init(rawValue:)) ?? .mono
    }

    static func store(_ face: Theme.Face, in defaults: UserDefaults) {
        defaults.set(face.rawValue, forKey: key)
    }

    /// The size stored by an earlier launch, 13 pt if there is none or it is not one of the sizes.
    static func storedSize(in defaults: UserDefaults) -> CGFloat {
        let size = CGFloat(defaults.double(forKey: sizeKey))
        return Theme.sizes.contains(size) ? size : Theme.actualSize
    }

    /// Draws every open tab in this font. Only attributes change: no tab is marked as edited and
    /// nothing is added to undo. Each tab keeps the same line at the top of its window, and its selection.
    static func choose(_ face: Theme.Face) {
        choice.pick(face)
        show()
        if !Checks.running { store(face, in: .standard) }
        SettingsWindow.lookChanged()
    }

    /// Another theme was picked, or the file of the one that is on changed.
    static func themeChanged(picked: Bool) {
        let new = face(named: Theme.theme?.font)
        if picked { choice.pick(themeWith: new) } else { choice = FontChoice(yours: choice.yours, theme: new, yoursWins: choice.yoursWins) }
        show()
    }

    private static func show() {
        if choice.shown != Theme.face { keepingPlaces { PlainEditorView.font = PlainEditorView.Font(choice.shown) } }
        if !Checks.running { UserDefaults.standard.set(choice.yoursWins, forKey: overThemeKey) }
    }

    /// The next size up (1) or down (-1), or nil at that end.
    static func size(_ step: Int) -> CGFloat? {
        let sizes = Theme.sizes
        let now = Theme.fontSize
        return step > 0 ? sizes.first { $0 > now } : sizes.last { $0 < now }
    }

    /// Draws every open tab at this size, the way `choose` changes the font.
    static func resize(to size: CGFloat) {
        guard size != Theme.fontSize, Theme.sizes.contains(size) else { return }
        keepingPlaces { PlainEditorView.fontSize = size }
        if !Checks.running { UserDefaults.standard.set(Double(size), forKey: sizeKey) }
        SettingsWindow.lookChanged()
    }

    private static func keepingPlaces(_ change: () -> Void) {
        let documents = NSDocumentController.shared.documents.compactMap { $0 as? Document }
        let kept = documents.map { document -> (EditorWindowController, EditorWindowController.Place, [NSValue])? in
            guard let controller = document.editorController else { return nil }
            return (controller, controller.place(), controller.textView.selectedRanges)
        }
        change()
        for case let (controller, place, selection)? in kept {
            controller.restore(place, selection: selection)
            controller.reviewPanel?.refreshLook()
        }
    }
}
