import AppKit
import PlainKit

/// View > Font: the font of the text, System Mono or System Sans, and View > Bigger, Smaller and
/// Actual Size: its size. Each applies to every tab at once and is remembered across launches. A check
/// run starts in System Mono at 13 pt and remembers nothing.
enum Fonts {
    static let key = "PlainFont"
    static let sizeKey = "PlainFontSize"
    /// View > Show Contents: the contents card over the text.
    static let contentsKey = "PlainShowContents"

    /// The choice stored by an earlier launch, System Mono if there is none.
    static func stored(in defaults: UserDefaults) -> Theme.Face {
        defaults.string(forKey: key).flatMap(Theme.Face.init(rawValue:)) ?? .mono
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
        guard face != Theme.face else { return }
        keepingPlaces { PlainEditorView.font = face == .mono ? .systemMono : .systemSans }
        if !Checks.running { store(face, in: .standard) }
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
