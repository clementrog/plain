#if os(macOS)
import AppKit

/// The Format and Table menus of Plain, ready for a host app's menu bar. Their items have no
/// target: they go to the PlainKit view that has the keyboard, and are off everywhere else.
extension PlainEditorView {
    /// The Format menu, in order. A nil command is a separator.
    static let formatItems: [(title: String, command: FormatEdit.Command?, key: String, modifiers: NSEvent.ModifierFlags)] = {
        let command: NSEvent.ModifierFlags = [.command], shift: NSEvent.ModifierFlags = [.command, .shift]
        let option: NSEvent.ModifierFlags = [.command, .option]
        var items: [(String, FormatEdit.Command?, String, NSEvent.ModifierFlags)] = [
            ("Bold", .bold, "b", command), ("Italic", .italic, "i", command),
            ("Strikethrough", .strikethrough, "x", shift), ("Code", .code, "c", shift),
            ("", nil, "", []),
            ("Link", .link, "k", shift),
            ("", nil, "", []),
        ]
        for level in 1...6 {
            items.append(("Heading \(level)", FormatEdit.Command(rawValue: FormatEdit.Command.heading1.rawValue + level - 1), "\(level)", option))
        }
        items += [
            ("Body Text", .body, "0", option),
            ("", nil, "", []),
            ("Bulleted List", .bulletList, "8", shift), ("Numbered List", .numberedList, "7", shift),
            ("Task", .taskList, "l", shift), ("Tick Task", .tickTask, "u", shift),
            ("Quote", .quote, "9", shift), ("Code Block", .codeBlock, "c", option),
        ]
        return items
    }()

    @discardableResult
    private static func add(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String,
                            _ modifiers: NSEvent.ModifierFlags = [.command], tag: Int = 0) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.tag = tag
        menu.addItem(item)
        return item
    }

    /// Edits of the Markdown, made by the text view: see `FormatEdit`. Command… ⌘K (every one of
    /// them and of the Table menu, in a list to filter), Bold ⌘B, Italic ⌘I, Link ⇧⌘K, Open Link
    /// ⌘Return, headings ⌥⌘1 to ⌥⌘6, lists, tasks, quote and code block.
    public static func formatMenu() -> NSMenu {
        let format = NSMenu(title: "Format")
        add(format, "Command…", #selector(EditorTextView.showCommands(_:)), "k")
        format.addItem(.separator())
        for entry in formatItems {
            guard let command = entry.command else {
                format.addItem(.separator())
                continue
            }
            add(format, entry.title, #selector(EditorTextView.format(_:)), entry.key, entry.modifiers, tag: command.rawValue)
            if command == .link {
                add(format, "Open Link", #selector(EditorTextView.openLinkAtCaret(_:)), "\r")
            }
        }
        // A list of links to the headings, kept in line with them: see Contents.swift.
        add(format, "Table of Contents", #selector(EditorTextView.insertContents(_:)), "")
        // A file from the host's chooser, on its own line: see Media.swift.
        add(format, "Insert Picture, Movie or Drawing\u{2026}", #selector(EditorTextView.insertMedia(_:)), "")
        return format
    }

    /// Edits of the Markdown of a table, made by the text view: see `TableEdit`. Insert Table ⌥⌘T,
    /// rows and columns, Line Up Columns ⌥⌘L.
    public static func tableMenu() -> NSMenu {
        let table = NSMenu(title: "Table")
        add(table, "Insert Table", #selector(EditorTextView.insertTable(_:)), "t", [.command, .option])
        table.addItem(.separator())
        for entry in EditorTextView.tableCommands {
            add(table, entry.title, #selector(EditorTextView.editTable(_:)), entry.key, entry.modifiers, tag: entry.command.rawValue)
            if entry.command == .columnRight { table.addItem(.separator()) }
        }
        table.addItem(.separator())
        add(table, "Line Up Columns", #selector(EditorTextView.lineUpTable(_:)), "l", [.command, .option])
        return table
    }
}

#endif
