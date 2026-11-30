import AppKit
import PlainKit

/// The list of every shortcut, from the "?" in the title bar and from ⌘/.
extension SelfTest {
    func testShortcutsList() async {
        let url = write("help/help.md", "Some text.\n")
        guard let document = await open(url), let controller = document.editorController, let window = window(document) else {
            check("shortcuts list: opens", false)
            return
        }
        let before = stamp(url)
        guard await keysArrive(in: document, "shortcuts list") else { return }
        let popover = Shortcuts.popover
        guard let button = controller.helpButton else {
            check("shortcuts list: the window has a ? button in its title bar", false)
            return
        }
        check("shortcuts list: the window has a ? button in its title bar", button.window === window && !button.isHidden,
              "\(String(describing: button.window))")

        // A real click on the ?: the list opens under it; a second one closes it.
        let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        await click(at: center, in: window)
        await until(2) { popover.isShown }
        check("shortcuts list: a click on ? shows the list", popover.isShown)
        let labels = (popover.contentViewController?.view as? NSScrollView)?.documentView.map(texts(in:)) ?? []
        check("shortcuts list: it holds the Format menu, Bold with ⌘B, and the keys in no menu",
              labels.contains("Format") && labels.contains("Bold") && labels.contains("⌘B") && labels.contains("Elsewhere"),
              "\(labels.prefix(12))")
        Shortcuts.toggle(from: button)
        await until(2) { !popover.isShown }
        check("shortcuts list: it closes", !popover.isShown)

        // ⌘/ opens it from the keyboard, and ⌘/ again closes it.
        window.makeFirstResponder(textView(document))
        await press("/", [.command])
        await until(2) { popover.isShown }
        check("shortcuts list: ⌘/ shows the list", popover.isShown)
        await press("/", [.command])
        await until(2) { !popover.isShown }
        check("shortcuts list: ⌘/ again hides it", !popover.isShown)

        check("shortcuts list: the text and the file are as they were",
              document.content.snapshot() == "Some text.\n" && stamp(url) == before && !document.isDocumentEdited)
    }

    /// The text of every label and text view in a view.
    func texts(in view: NSView) -> [String] {
        let own = (view as? NSTextField)?.stringValue ?? (view as? NSTextView)?.string
        return (own.map { [$0] } ?? []) + view.subviews.flatMap(texts(in:))
    }
}
