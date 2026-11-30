import AppKit
import PlainKit

/// Every shortcut, in one list: from the "?" button at the right of each window's title bar, and
/// from Help > Keyboard Shortcuts (⌘/). Built from the menus, so it always says what they do, then
/// the keys that are in no menu.
enum Shortcuts {
    struct Row: Equatable {
        var keys: String
        var name: String
    }

    struct Section: Equatable {
        var title: String
        var rows: [Row]
    }

    /// The keys that are read from the key itself or from a click, not from a menu.
    static let elsewhere = Section(title: "Elsewhere", rows: [
        Row(keys: "⌘1 to ⌘8, ⌘9", name: "Go to that tab, to the last tab"),
        Row(keys: "⌃Tab, ⌃⇧Tab", name: "Next tab, previous tab"),
        Row(keys: "⌃A, ⌃E", name: "Start, end of the line"),
        Row(keys: "⇧⌘←, ⇧⌘→", name: "Select to the start, to the end of the line"),
        Row(keys: "⌘-click", name: "Open the link clicked"),
        Row(keys: "/", name: "At the start of a line: insert a heading, list, task, quote, code block, table or divider"),
        Row(keys: "/table, Return", name: "Make an empty table on that line"),
        Row(keys: "Tab, ⇧Tab", name: "In a table: next cell, previous cell. Tab in the last cell adds a row"),
    ])

    /// One section per menu that has shortcuts, in the order of the menu bar, submenus included.
    static func sections(of menu: NSMenu) -> [Section] {
        var sections: [Section] = []
        for item in menu.items {
            guard let submenu = item.submenu else { continue }
            let rows = rows(of: submenu)
            if !rows.isEmpty { sections.append(Section(title: submenu.title, rows: rows)) }
        }
        return sections + [elsewhere]
    }

    private static func rows(of menu: NSMenu) -> [Row] {
        menu.items.flatMap { item -> [Row] in
            if let submenu = item.submenu { return rows(of: submenu) }
            guard !item.keyEquivalent.isEmpty else { return [] }
            return [Row(keys: keys(item.keyEquivalent, item.keyEquivalentModifierMask), name: item.title)]
        }
    }

    /// The keys as macOS writes them in menus: ⌃⌥⇧⌘ then the key.
    static func keys(_ key: String, _ modifiers: NSEvent.ModifierFlags) -> String { Commands.keys(key, modifiers) }

    // MARK: The list on screen

    /// The popover that shows the list, one for the app, put under the button of the window in front.
    @MainActor static let popover: NSPopover = {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = ListController()
        return popover
    }()

    /// Help > Keyboard Shortcuts and the "?" button: shows the list, or hides it when it is shown.
    @MainActor static func toggle(from button: NSView?) {
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        guard let button, button.window != nil else { return NSSound.beep() }
        (popover.contentViewController as? ListController)?.reload()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
    }

    /// The "?" button for a window's title bar, at its right.
    @MainActor static func titlebarButton(target: AnyObject, action: Selector) -> NSTitlebarAccessoryViewController {
        let image = NSImage(systemSymbolName: "questionmark.circle", accessibilityDescription: "Keyboard Shortcuts")!
        let button = NSButton(image: image, target: target, action: action)
        button.isBordered = false
        button.toolTip = "Keyboard Shortcuts (⌘/)"
        button.setAccessibilityLabel("Keyboard Shortcuts")
        button.contentTintColor = .secondaryLabelColor
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 34, height: 28))
        button.frame = NSRect(x: 6, y: 4, width: 20, height: 20)
        // AppKit makes the holder as tall as the title bar: the button stays on its middle.
        button.autoresizingMask = [.minYMargin, .maxYMargin]
        holder.addSubview(button)
        let accessory = NSTitlebarAccessoryViewController()
        accessory.view = holder
        accessory.layoutAttribute = .trailing
        return accessory
    }

    /// The list: a title per menu, then its keys on the left and what they do on the right.
    final class ListController: NSViewController {
        private let stack = NSStackView()

        override func loadView() {
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 2
            stack.edgeInsets = NSEdgeInsets(top: 14, left: 18, bottom: 16, right: 18)
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 440, height: 560))
            scroll.hasVerticalScroller = true
            scroll.drawsBackground = false
            let document = FlippedView()
            document.addSubview(stack)
            stack.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: document.topAnchor),
                stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
                stack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
            ])
            scroll.documentView = document
            document.translatesAutoresizingMaskIntoConstraints = false
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
            view = scroll
            reload()
        }

        /// The menus as they are now.
        func reload() {
            _ = view
            stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
            let sections = NSApp.mainMenu.map(Shortcuts.sections(of:)) ?? [Shortcuts.elsewhere]
            for (index, section) in sections.enumerated() {
                let title = NSTextField(labelWithString: section.title)
                title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
                if index > 0 { stack.setCustomSpacing(12, after: stack.arrangedSubviews.last!) }
                stack.addArrangedSubview(title)
                stack.setCustomSpacing(6, after: title)
                let grid = NSGridView(views: section.rows.map { row in
                    let keys = NSTextField(labelWithString: row.keys)
                    keys.font = .systemFont(ofSize: NSFont.smallSystemFontSize + 1)
                    keys.textColor = .secondaryLabelColor
                    let name = NSTextField(wrappingLabelWithString: row.name)
                    name.font = .systemFont(ofSize: NSFont.smallSystemFontSize + 1)
                    name.preferredMaxLayoutWidth = 260
                    return [keys, name]
                })
                grid.columnSpacing = 16
                grid.rowSpacing = 4
                grid.column(at: 0).width = 120
                grid.rowAlignment = .firstBaseline
                stack.addArrangedSubview(grid)
            }
        }
    }

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }
}
