import AppKit
import PlainKit

/// The Welcome tab: what Plain does, in Markdown that shows it. It opens by itself the first time
/// Plain starts with no file, and from Help > Welcome to Plain. It is no file: an untitled tab
/// holding the text bundled with the app, which closes without a question until it is edited.
enum Welcome {
    static let shownKey = "PlainWelcomeShown"

    /// The first time, opens the Welcome tab, marks it shown and returns true. Then false.
    static func showIfFirstTime(in defaults: UserDefaults) -> Bool {
        guard !defaults.bool(forKey: shownKey), show() else { return false }
        defaults.set(true, forKey: shownKey)
        return true
    }

    /// Selects the Welcome tab, or opens one when there is none.
    @discardableResult
    static func show() -> Bool {
        let controller = NSDocumentController.shared
        if let open = controller.documents.first(where: { ($0 as? Document)?.isWelcomeTab == true }) {
            open.showWindows()
            return true
        }
        guard let url = Bundle.main.url(forResource: "Welcome", withExtension: "md"),
              let data = try? Data(contentsOf: url),
              let document = try? controller.makeUntitledDocument(ofType: DocumentController.markdownType) as? Document,
              (try? document.loadWelcome(data)) != nil else { return false }
        controller.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
        return true
    }
}
