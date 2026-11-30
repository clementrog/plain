import AppKit

/// File > Rename… and a double-click on the tab's name: a small field under the name, holding
/// the file's name with the part before the extension selected, as Finder does. Return renames the
/// file on disk (`Document.renameFile`), Escape or a click elsewhere changes nothing. A refused name
/// is said under the field, which stays open. An untitled tab asks where to save, as Save As does.
@MainActor
final class Rename: NSObject, NSTextFieldDelegate, NSPopoverDelegate {
    /// The field open now, for the self-test.
    private(set) static var current: Rename?

    let document: Document
    let popover = NSPopover()
    let field = NSTextField()
    let message = NSTextField(wrappingLabelWithString: "")

    private init(_ document: Document) {
        self.document = document
        super.init()
        let name = document.fileURL?.lastPathComponent ?? ""
        field.stringValue = name
        field.delegate = self
        field.lineBreakMode = .byTruncatingMiddle
        field.cell?.isScrollable = true
        field.setAccessibilityLabel("New name")
        message.textColor = .systemRed
        message.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        message.isHidden = true
        let stack = NSStackView(views: [field, message])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        field.widthAnchor.constraint(equalToConstant: 280).isActive = true
        message.preferredMaxLayoutWidth = 280
        let controller = NSViewController()
        controller.view = stack
        popover.contentViewController = controller
        popover.behavior = .transient
        popover.delegate = self
    }

    /// Opens the field for the document's tab, under its title or the tab itself.
    static func begin(_ document: Document, at anchor: (view: NSView, rect: NSRect)? = nil) {
        guard document.fileURL != nil else {
            document.saveAs(nil)
            return
        }
        guard let window = document.editorController?.window else { return }
        current?.popover.close()
        let rename = Rename(document)
        current = rename
        let place = anchor ?? titleAnchor(in: window)
        rename.popover.show(relativeTo: place.rect, of: place.view, preferredEdge: .maxY)
        rename.popover.contentViewController?.view.window?.makeKeyAndOrderFront(nil)
        rename.popover.contentViewController?.view.window?.makeFirstResponder(rename.field)
        // The name without its extension is selected: what is typed replaces it.
        let name = rename.field.stringValue as NSString
        let base = document.fileURL?.pathExtension.isEmpty == false ? name.deletingPathExtension : name as String
        rename.field.currentEditor()?.selectedRange = NSRange(location: 0, length: (base as NSString).length)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            commit()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            popover.close()
            return true
        default:
            return false
        }
    }

    private func commit() {
        do {
            try document.renameFile(to: field.stringValue)
            popover.close()
        } catch {
            message.stringValue = error.localizedDescription
            message.isHidden = false
        }
    }

    func popoverDidClose(_ notification: Notification) {
        if Self.current === self { Self.current = nil }
        // The keyboard goes back to the text.
        if let controller = document.editorController { controller.window?.makeFirstResponder(controller.textView) }
    }

    // MARK: Where the title is

    /// The name on the tab in front when the window shows its row of tabs, else the title in the
    /// title bar, else the middle of the title bar.
    static func titleAnchor(in window: NSWindow) -> (view: NSView, rect: NSRect) {
        if let strip = strip(of: window), let name = strip.frontNameRect { return (strip, name) }
        if let title = titleField(in: window) { return (title, title.bounds) }
        let frame = window.contentView?.superview ?? window.contentView!
        let top = window.contentLayoutRect.maxY
        let rect = NSRect(x: frame.bounds.midX - 40, y: top, width: 80, height: max(1, frame.bounds.maxY - top))
        return (frame, frame.convert(rect, from: nil))
    }

    /// Plain's row of tabs, while it shows tabs. See Tabs.swift.
    private static func strip(of window: NSWindow) -> TabStrip? {
        guard let strip = (window.windowController as? EditorWindowController)?.tabStrip, strip.showsTabs else { return nil }
        return strip
    }

    private static func titleField(in window: NSWindow) -> NSView? {
        guard let frame = window.contentView?.superview, let content = window.contentView else { return nil }
        return views(in: frame) {
            ($0 as? NSTextField)?.stringValue == window.title && !$0.isDescendant(of: content) && !$0.isHiddenOrHasHiddenAncestor
        }.first
    }

    private static func views(in view: NSView, _ matching: (NSView) -> Bool) -> [NSView] {
        (matching(view) ? [view] : []) + view.subviews.flatMap { views(in: $0, matching) }
    }

    // MARK: The double-click

    /// A double-click on the name of the tab in front, or on the title in the title bar, opens the
    /// field. Returns whether the click was handled. Clicks in the text, on a tab's counts or ×,
    /// and elsewhere are passed through.
    static func takeDoubleClick(_ event: NSEvent) -> Bool {
        guard event.type == .leftMouseDown, event.clickCount == 2, event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
              let window = event.window, let document = window.windowController?.document as? Document,
              let content = window.contentView else { return false }
        let point = event.locationInWindow
        func under(_ view: NSView) -> Bool { !view.isHidden && view.convert(view.bounds, to: nil).contains(point) }
        guard !under(content) else { return false }
        let anchor: (view: NSView, rect: NSRect)
        if let strip = strip(of: window) {
            guard let name = strip.frontNameRect, strip.convert(name, to: nil).contains(point) else { return false }
            anchor = (strip, name)
        } else if let title = titleField(in: window), under(title) {
            anchor = (title, title.bounds)
        } else {
            return false
        }
        DispatchQueue.main.async { begin(document, at: anchor) }
        return true
    }
}

extension Document {
    /// File > Rename…: the standard item, Plain's own field.
    override func rename(_ sender: Any?) { Rename.begin(self) }
}
