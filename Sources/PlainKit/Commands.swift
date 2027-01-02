#if os(macOS)
import AppKit

/// Two quick lists of commands. `/` at the start of a line's content opens the blocks to insert
/// there, at the caret, the way `@` opens files: the keyboard stays in the text and what is typed
/// after the `/` filters. ⌘K opens every Format and Table command in a panel with a search
/// field, the way ⇧⌘O opens the headings, and runs the one picked as its menu item would.
/// The filter and the edits are pure and here too; the lists are built once.
package enum Commands {
    /// What a block of the `/` menu does.
    package enum Action: Equatable {
        case format(FormatEdit.Command)
        case table
        case divider
        /// A table of contents, at these levels, or at those the headings call for.
        case contents([Int]?)
        /// A picture, a movie or a drawing, from the host's file chooser. See Media.swift.
        case media(MediaKind)
    }

    package struct Block {
        package let title: String
        /// What stands for it in the marker column, dimmed before the title.
        package let marker: String
        package let aliases: [String]
        package var action: Action
        /// What shows at the right of the row: the levels of a table of contents.
        package var hint: String? = nil
    }

    /// The `/` menu's table of contents, and what finds it.
    static let contentsBlock = Block(title: "Table of Contents", marker: "\u{00A7}", aliases: ["toc", "contents", "index", "outline"],
                                     action: .contents(nil))

    /// Other words that find a Format command, in both lists.
    static func aliases(_ command: FormatEdit.Command) -> [String] {
        switch command {
        case .bold: return ["strong"]
        case .italic: return ["emphasis"]
        case .strikethrough: return ["strike", "~~"]
        case .code: return ["inline", "`"]
        case .link: return ["url", "[]()"]
        case .heading1: return ["h1", "#", "title"]
        case .heading2: return ["h2", "##"]
        case .heading3: return ["h3", "###"]
        case .heading4: return ["h4", "####"]
        case .heading5: return ["h5", "#####"]
        case .heading6: return ["h6", "######"]
        case .body: return ["text", "paragraph", "plain"]
        case .bulletList: return ["ul", "bullet", "-"]
        case .numberedList: return ["ol", "1."]
        case .taskList: return ["todo", "checkbox", "[ ]"]
        case .tickTask: return ["done", "check", "[x]"]
        case .quote: return [">", "blockquote"]
        case .codeBlock: return ["code", "```", "fence"]
        }
    }

    /// The `/` menu, in order.
    package static let blocks: [Block] = {
        func block(_ title: String, _ marker: String, _ command: FormatEdit.Command) -> Block {
            Block(title: title, marker: marker, aliases: aliases(command), action: .format(command))
        }
        return [
            block("Text", "¶", .body),
            block("Heading 1", "#", .heading1),
            block("Heading 2", "##", .heading2),
            block("Heading 3", "###", .heading3),
            block("Bulleted List", "•", .bulletList),
            block("Numbered List", "1.", .numberedList),
            block("Task", "[ ]", .taskList),
            block("Quote", "\u{201C}", .quote),
            block("Code Block", "{ }", .codeBlock),
            Block(title: "Table", marker: "\u{229E}", aliases: ["|", "grid"], action: .table),
            Block(title: "Picture", marker: "\u{25A3}", aliases: ["image", "img", "photo", "screenshot"], action: .media(.picture)),
            Block(title: "Movie", marker: "\u{25B7}", aliases: ["video", "clip"], action: .media(.movie)),
            Block(title: "Drawing", marker: "\u{270E}", aliases: ["excalidraw", "diagram"], action: .media(.drawing)),
            Block(title: "Divider", marker: "\u{2014}", aliases: ["hr", "---", "***", "rule", "line", "separator"], action: .divider),
            contentsBlock,
        ]
    }()

    /// Whether what is typed finds a command: the whole title starts with it, each of its words
    /// starts a word of the title (`num l`), or an alias starts with it (`h2`, `#`, `todo`).
    /// Case and accents do not count.
    package static func matches(_ query: String, title: String, aliases: [String]) -> Bool {
        func fold(_ string: String) -> String { string.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        let query = fold(query.trimmingCharacters(in: .whitespaces))
        guard !query.isEmpty else { return true }
        let title = fold(title)
        if title.hasPrefix(query) { return true }
        let words = title.split(separator: " ")
        if query.split(separator: " ").allSatisfy({ part in words.contains { $0.hasPrefix(part) } }) { return true }
        return aliases.contains { fold($0).hasPrefix(query) }
    }

    // MARK: The `/` menu: where it starts

    /// What may come before the `/` on its line, after the indent and quote markers: nothing, or a
    /// list marker and its one blank, with a task's box.
    private static let listMarker = try! NSRegularExpression(pattern: #"^(?:[-*+]|[0-9]{1,9}[.)])[ \t](?:\[[ xX]\][ \t])?$"#)

    /// Whether a `/` at `index` starts the content of its line: only blanks and `>` before it, then
    /// at most a list marker. Not after any other text or blank. Code and front matter are the
    /// caller's to rule out, from the styling.
    package static func slashStarts(at index: Int, in text: NSString) -> Bool {
        guard index >= 0, index < text.length, text.character(at: index) == 0x2F else { return false }
        let line = TableEdit.lineContents(at: index, in: text)
        let start = containerEnd(of: line, in: text)
        guard start < index else { return start == index }
        let marker = text.substring(with: NSRange(start..<index))
        return listMarker.firstMatch(in: marker, range: NSRange(location: 0, length: (marker as NSString).length)) != nil
    }

    /// Where a line's indent and quote markers end.
    private static func containerEnd(of line: NSRange, in text: NSString) -> Int {
        var index = line.location
        while index < NSMaxRange(line), TableEdit.isBlank(text.character(at: index)) || text.character(at: index) == 62 { index += 1 }
        return index
    }

    /// The line ending of the line, or the text's first one when it has none, or `\n`.
    private static func ending(of line: NSRange, in text: NSString) -> String {
        let whole = text.lineRange(for: NSRange(location: line.location, length: 0))
        if NSMaxRange(whole) > NSMaxRange(line) { return text.substring(with: NSRange(NSMaxRange(line)..<NSMaxRange(whole))) }
        let newline = text.range(of: "\n")
        guard newline.location != NSNotFound else { return "\n" }
        return newline.location > 0 && text.character(at: newline.location - 1) == 13 ? "\r\n" : "\n"
    }

    // MARK: The `/` menu: what a pick does

    /// The change a pick makes: `/` at `anchor` and what was typed after it, up to `end`, go, and
    /// the block is made on the caret's line, as one replacement. A heading, a list, a task, a
    /// quote or Text changes the line, and leaves it as it is when it is that already. A code
    /// block, a divider or a table takes the line's place when nothing else is on it, list marker
    /// included; with other text left, it goes on its own line under it, in the same quote or
    /// indent. A table needs the text's styling, `styled`: none in code, front matter or HTML.
    package static func slash(_ action: Action, anchor: Int, end: Int, text: NSString,
                              styled: (styles: [UInt64], tables: [TableShape], body: Int)? = nil) -> FormatEdit.Change? {
        let line = TableEdit.lineContents(at: anchor, in: text)
        guard anchor >= line.location, end > anchor, end <= NSMaxRange(line) else { return nil }
        let container = containerEnd(of: line, in: text)
        let prefix = text.substring(with: NSRange(line.location..<container))
        let marker = text.substring(with: NSRange(container..<anchor))
        let rest = text.substring(with: NSRange(end..<NSMaxRange(line)))
        let alone = rest.utf16.allSatisfy(TableEdit.isBlank)
        let newline = ending(of: line, in: text)
        let typed = NSRange(anchor..<end)
        func length(_ string: String) -> Int { (string as NSString).length }

        switch action {
        case .format(.codeBlock):
            let open = prefix + "```" + newline + prefix
            let block = open + newline + prefix + "```"
            if alone {
                return FormatEdit.Change(range: NSRange(line.location..<NSMaxRange(line)), text: block,
                                         selection: NSRange(location: line.location + length(open), length: 0))
            }
            return FormatEdit.Change(range: NSRange(anchor..<NSMaxRange(line)), text: rest + newline + block,
                                     selection: NSRange(location: anchor + length(rest + newline + open), length: 0))
        case .divider:
            if alone {
                let made = prefix + "***" + newline + prefix
                return FormatEdit.Change(range: NSRange(line.location..<NSMaxRange(line)), text: made,
                                         selection: NSRange(location: line.location + length(made), length: 0))
            }
            return FormatEdit.Change(range: NSRange(anchor..<NSMaxRange(line)), text: rest + newline + prefix + "***",
                                     selection: NSRange(location: anchor, length: 0))
        case .table:
            guard let styled, styled.styles.count == text.length else { return nil }
            // Through Insert Table, on the text without what goes. Its tables are only looked at on
            // the caret's line, which none of the text after it can reach.
            let removed = alone ? NSRange(container..<end) : typed
            let without = text.replacingCharacters(in: removed, with: "") as NSString
            var styles = styled.styles
            styles.removeSubrange(removed.location..<NSMaxRange(removed))
            guard let made = TableEdit.insertTable(selection: NSRange(location: removed.location, length: 0), text: without,
                                                   styles: styles, tables: styled.tables, body: styled.body),
                  let range = made.range else { return nil }
            return compose(text, removing: removed, then: FormatEdit.Change(range: range, text: made.text,
                                                                             selection: NSRange(location: made.caret, length: 0)))
        case .contents, .media:
            return nil // made by the view, which knows the headings or asks the host: see `insertContents`, `insertMedia`
        case let .format(command):
            let without = text.replacingCharacters(in: typed, with: "") as NSString
            let isTask = marker.contains("["), isNumber = marker.first?.isNumber == true
            let already: Bool
            switch command {
            case .bulletList: already = !marker.isEmpty && !isTask && !isNumber
            case .numberedList: already = isNumber
            case .taskList: already = isTask
            case .quote: already = prefix.contains(">")
            default: already = false
            }
            let caret = NSRange(location: anchor, length: 0)
            guard !already, let change = FormatEdit.edit(command, selection: caret, text: without) else {
                return FormatEdit.Change(range: typed, text: "", selection: caret)
            }
            return compose(text, removing: typed, then: change)
        }
    }

    /// One replacement for two: `removing` taken out of `text`, then `change` made on what is left.
    /// It runs from the first place either touches to the last.
    static func compose(_ text: NSString, removing removed: NSRange, then change: FormatEdit.Change) -> FormatEdit.Change {
        let without = text.replacingCharacters(in: removed, with: "") as NSString
        let after = without.replacingCharacters(in: change.range, with: change.text) as NSString
        let start = min(change.range.location <= removed.location ? change.range.location : change.range.location + removed.length,
                        removed.location)
        let end = max(NSMaxRange(change.range) < removed.location ? NSMaxRange(change.range) : NSMaxRange(change.range) + removed.length,
                      NSMaxRange(removed))
        let grown = after.length - text.length
        return FormatEdit.Change(range: NSRange(start..<end), text: after.substring(with: NSRange(start..<(end + grown))),
                                 selection: change.selection)
    }


    // MARK: The ⌘K palette

    /// The palette's commands: the Format and Table menus' items, in their order, made once. Its
    /// own item and separators left out.
    @MainActor package static let paletteItems: [NSMenuItem] = [PlainEditorView.formatMenu(), PlainEditorView.tableMenu()]
        .flatMap(\.items).filter { !$0.isSeparatorItem && $0.action != #selector(EditorTextView.showCommands(_:)) }
        + navigateItems

    /// The palette's Navigate and View rows: the host's Edit and View items Plain has too.
    @MainActor static let navigateItems: [NSMenuItem] = {
        func item(_ title: String, _ action: Selector, _ key: String, _ modifiers: NSEvent.ModifierFlags) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            return item
        }
        return [
            item("Go to Section\u{2026}", #selector(EditorTextView.showHeadings(_:)), "o", [.command, .shift]),
            item("Next Change", #selector(PlainEditorView.nextChange(_:)), "g", [.command, .option]),
            item("Previous Change", #selector(PlainEditorView.previousChange(_:)), "g", [.command, .option, .shift]),
            item("Show Contents", #selector(EditorTextView.toggleContents(_:)), "s", [.control, .command]),
            item("Show Notes in Margin", #selector(EditorTextView.toggleNotesMargin(_:)), "m", [.control, .command]),
        ]
    }()

    /// The words that find a menu item besides its title.
    @MainActor package static func aliases(of item: NSMenuItem) -> [String] {
        switch item.action {
        case #selector(EditorTextView.format(_:)): return FormatEdit.Command(rawValue: item.tag).map(aliases) ?? []
        case #selector(EditorTextView.insertTable(_:)): return ["|", "grid"]
        case #selector(EditorTextView.lineUpTable(_:)): return ["align", "table"]
        case #selector(EditorTextView.editTable(_:)): return ["table"]
        case #selector(EditorTextView.openLinkAtCaret(_:)): return ["url"]
        case #selector(EditorTextView.insertContents(_:)): return contentsBlock.aliases
        case #selector(EditorTextView.insertMedia(_:)):
            return ["image", "img", "photo", "screenshot", "video", "clip", "excalidraw", "diagram", "media"]
        case #selector(EditorTextView.showHeadings(_:)): return ["heading", "jump", "section", "goto"]
        case #selector(PlainEditorView.nextChange(_:)), #selector(PlainEditorView.previousChange(_:)): return ["diff", "edit"]
        case #selector(EditorTextView.toggleContents(_:)): return ["toc", "outline", "card", "hide"]
        default: return []
        }
    }

    /// The keys as macOS writes them in menus: ⌃⌥⇧⌘ then the key.
    package static func keys(_ key: String, _ modifiers: NSEvent.ModifierFlags) -> String {
        var out = ""
        if modifiers.contains(.control) { out += "⌃" }
        if modifiers.contains(.option) { out += "⌥" }
        if modifiers.contains(.shift) { out += "⇧" }
        if modifiers.contains(.command) { out += "⌘" }
        let named: [Int: String] = [NSUpArrowFunctionKey: "↑", NSDownArrowFunctionKey: "↓", NSLeftArrowFunctionKey: "←",
                                    NSRightArrowFunctionKey: "→", NSBackspaceCharacter: "⌫", NSDeleteCharacter: "⌫",
                                    NSCarriageReturnCharacter: "Return", NSTabCharacter: "Tab"]
        if let unit = key.utf16.first, key.utf16.count == 1, let name = named[Int(unit)] { return out + name }
        return out + key.uppercased()
    }

    /// Key caps for a host's own views, drawn as the palette draws them (`KeyCaps`), at any height.
    package static func capsWidth(_ caps: [String], height: CGFloat) -> CGFloat { KeyCaps.width(of: caps, height: height) }
    package static func drawCaps(_ caps: [String], x: CGFloat, midY: CGFloat, height: CGFloat, radius: CGFloat, fill: NSColor, ink: NSColor) {
        KeyCaps.draw(caps, x: x, midY: midY, height: height, radius: radius, fill: fill, ink: ink)
    }

    /// One cap per key, each modifier on its own, Return as ↵, Tab as ⇥.
    package static func caps(_ keys: String) -> [String] {
        var caps: [String] = []
        var rest = Substring(keys)
        while let first = rest.first, "⌃⌥⇧⌘".contains(first) {
            caps.append(String(first))
            rest = rest.dropFirst()
        }
        switch rest {
        case "": break
        case "Return": caps.append("\u{21B5}")
        case "Tab": caps.append("\u{21E5}")
        default: caps.append(String(rest))
        }
        return caps
    }

    /// The palette's sections, in order, each under its header.
    package enum Section: CaseIterable {
        case agent, text, blocks, table, navigate, view

        var title: String {
            switch self {
            case .agent: return "Agent"
            case .text: return "Text"
            case .blocks: return "Blocks"
            case .table: return "Table"
            case .navigate: return "Navigate"
            case .view: return "View"
            }
        }

        /// The sign before the header's name. The Agent header shows the writer's logo instead.
        var sign: String {
            switch self {
            case .agent: return ""
            case .text: return "Aa"
            case .blocks: return "¶"
            case .table: return "\u{229E}"
            case .navigate: return "\u{2192}"
            case .view: return "\u{25EB}"
            }
        }
    }

    /// One command of the palette: an item of the Format or Table menu, or the host's Agent row.
    package struct Command {
        package var title: String
        let keys: String
        let aliases: [String]
        package let section: Section
        package let item: NSMenuItem?
        package let agent: AgentCommand?
        package var host: HostCommand? = nil
        /// At the right, before the keys: the levels of a table of contents.
        package var hint: String? = nil
        /// Picking it opens a list of its own (Go to Section…): a chevron after the keys.
        var opens: Bool { item?.action == #selector(EditorTextView.showHeadings(_:)) }
        var isContents: Bool { item?.action == #selector(EditorTextView.insertContents(_:)) }
    }

    /// The palette's commands in its order: the Agent row first, then the menu items, Text, Blocks
    /// and Table. `items` are the ones on now.
    @MainActor package static func commands(_ items: [NSMenuItem], agent: AgentCommand?, host: [HostCommand] = []) -> [Command] {
        let fromMenus = items.map { item in
            Command(title: item.title, keys: keys(item.keyEquivalent, item.keyEquivalentModifierMask), aliases: aliases(of: item),
                    section: section(of: item), item: item, agent: nil)
        }
        // Only the writer it names: "code" must not find a Codex row ahead of Code.
        let first = agent.map { agent -> [Command] in
            let writer = agent.writer.map { $0 == .codex ? ["codex"] : ["claude"] } ?? []
            return [Command(title: agent.title, keys: agent.keys, aliases: ["agent", "handoff"] + writer,
                            section: .agent, item: nil, agent: agent)]
        } ?? []
        // The host's own rows: after the Agent row, in its section, or last, under View.
        let hosted = host.map { Command(title: $0.title, keys: $0.keys, aliases: $0.aliases, section: $0.underView ? .view : .agent, item: nil, agent: nil, host: $0) }
        return first + Section.allCases.flatMap { section in
            let (ours, theirs) = (fromMenus.filter { $0.section == section }, hosted.filter { $0.section == section })
            return section == .agent ? theirs + ours : ours + theirs
        }
    }

    @MainActor static func section(of item: NSMenuItem) -> Section {
        if item.action == #selector(EditorTextView.openLinkAtCaret(_:)) { return .text }
        if item.action == #selector(EditorTextView.insertContents(_:))
            || item.action == #selector(EditorTextView.insertMedia(_:)) { return .blocks }
        if item.action == #selector(EditorTextView.toggleContents(_:))
            || item.action == #selector(EditorTextView.toggleNotesMargin(_:)) { return .view }
        if navigateItems.contains(where: { $0.action == item.action }) { return .navigate }
        guard item.action == #selector(EditorTextView.format(_:)), let command = FormatEdit.Command(rawValue: item.tag) else { return .table }
        switch command {
        case .bold, .italic, .strikethrough, .code, .link: return .text
        default: return .blocks
        }
    }

    /// The palette on screen, if any, and the view it acts on.
    @MainActor package static var shown: Palette?
    @MainActor static weak var owner: EditorTextView?

    /// The text changed under it, or a whole new text came: what it would act on is gone.
    @MainActor static func closePalette(of view: EditorTextView, giveBack: Bool = true) {
        guard owner === view, let shown, shown.isShown else { return }
        shown.close(giveBack: giveBack)
    }

    // MARK: The look of both lists

    /// The palette and `/` menu colours in light and dark.
    enum Paint {
        static func color(_ light: UInt32, _ dark: UInt32, _ themed: @escaping (ThemeFile.Side) -> ThemeFile.Color) -> NSColor {
            func color(_ value: UInt32) -> NSColor {
                NSColor(srgbRed: CGFloat(value >> 24 & 0xFF) / 255, green: CGFloat(value >> 16 & 0xFF) / 255,
                        blue: CGFloat(value >> 8 & 0xFF) / 255, alpha: CGFloat(value & 0xFF) / 255)
            }
            return Theme.role(light: color(light), dark: color(dark), themed)
        }

        static let back = color(0xFFFFFFFF, 0x26272BFF) { $0.panel }
        static let border = color(0x0000001A, 0xFFFFFF1A) { $0.line }
        static let field = color(0x0000000D, 0x333438FF) { $0.code }
        static let text = color(0x1D1D1FFF, 0xE8E8EAFF) { $0.text }
        static let secondary = color(0x86868BFF, 0x8D8E93FF) { $0.muted }
        static let selection = color(0x2F6BDEFF, 0x3166C9FF) { $0.accent }
        static let onSelection = Theme.onChoice
        static let rule = color(0x00000014, 0xFFFFFF14) { $0.line }
        /// The cap of the Return key, and the line beside it.
        static let strong = color(0x00000029, 0xFFFFFF33) { $0.line }
        static let claude = NSColor(srgbRed: 0xD9 / 255.0, green: 0x77 / 255.0, blue: 0x57 / 255.0, alpha: 1)
        static let marker = NSFont(name: "Menlo", size: 13) ?? .monospacedSystemFont(ofSize: 13, weight: .regular)
    }

    /// A filled shape with round corners, and a hairline border when it has one: the panels' face,
    /// the search field's well, the footer's rule.
    final class Box: NSView {
        private let radius: CGFloat
        private let fill: NSColor
        private let border: NSColor?

        init(radius: CGFloat, fill: NSColor, border: NSColor? = nil) {
            self.radius = radius
            self.fill = fill
            self.border = border
            super.init(frame: .zero)
            wantsLayer = true
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override var wantsUpdateLayer: Bool { true }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            needsDisplay = true
        }

        override func updateLayer() {
            guard let layer else { return }
            layer.cornerRadius = radius
            layer.cornerCurve = .continuous
            layer.masksToBounds = true
            effectiveAppearance.performAsCurrentDrawingAppearance {
                layer.backgroundColor = fill.cgColor
                layer.borderWidth = border == nil ? 0 : 1
                layer.borderColor = border?.cgColor
            }
        }
    }

    /// A selected row has a rounded blue fill and white text (a theme's accent, and words of the page's colour), even when its panel does not
    /// have keyboard focus.
    final class RowView: NSTableRowView {
        private let radius: CGFloat

        init(radius: CGFloat) {
            self.radius = radius
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override var isEmphasized: Bool {
            get { true }
            set {}
        }

        override func drawSelection(in dirtyRect: NSRect) {
            Paint.selection.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }
    }

    /// Each key has a faint rounded fill, 20 pt high with 5 pt corners, and
    /// dimmed text, white on a selected row. A chevron follows the keys for a
    /// command that opens a list of its own.
    final class KeyCaps: NSView {
        var caps: [String] = [] { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
        var chevron = false { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
        var selected = false { didSet { needsDisplay = true } }
        /// 20 pt high with 5 pt corners in the rows; 16 pt with 4 pt corners in the footer, as in the review panel.
        var height: CGFloat = 20 { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
        var radius: CGFloat = 5
        /// The ink and fill, when not the dimmed ones: the footer's Return key is in the label colour.
        var ink: NSColor? { didSet { needsDisplay = true } }
        var fill: NSColor?
        static let font = NSFont.systemFont(ofSize: 11)
        static let fill = Paint.color(0x0000000A, 0xFFFFFF0F) { $0.code }
        static let ink = Paint.color(0x737373FF, 0xA1A1A1FF) { $0.muted }
        private static let gap: CGFloat = 2, chevronWidth: CGFloat = 14

        private func width(of cap: String) -> CGFloat { Self.width(of: cap, height: height) }

        /// One cap's width: as wide as it is high at least, its key and 4 pt each side.
        static func width(of cap: String, height: CGFloat) -> CGFloat {
            max(height, ceil((cap as NSString).size(withAttributes: [.font: font]).width) + 8)
        }

        /// The width of caps side by side, 2 pt apart.
        static func width(of caps: [String], height: CGFloat) -> CGFloat {
            caps.map { width(of: $0, height: height) }.reduce(0, +) + CGFloat(max(caps.count - 1, 0)) * gap
        }

        /// The caps, from `x`, centred on `midY`: the one way Plain draws keys, here and in the
        /// review panel (16 pt high there, 4 pt corners).
        static func draw(_ caps: [String], x: CGFloat, midY: CGFloat, height: CGFloat, radius: CGFloat, fill: NSColor, ink: NSColor) {
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
            var left = x
            for cap in caps {
                let box = NSRect(x: left, y: (midY - height / 2).rounded(), width: width(of: cap, height: height), height: height)
                fill.setFill()
                NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius).fill()
                let size = (cap as NSString).size(withAttributes: attributes)
                (cap as NSString).draw(at: NSPoint(x: box.midX - size.width / 2, y: box.midY - size.height / 2), withAttributes: attributes)
                left += box.width + gap
            }
        }

        override var intrinsicContentSize: NSSize {
            let caps = self.caps.map(width(of:)).reduce(0, +) + CGFloat(max(self.caps.count - 1, 0)) * Self.gap
            return NSSize(width: caps + (chevron ? Self.chevronWidth + (caps > 0 ? 4 : 0) : 0), height: height)
        }

        override var allowsVibrancy: Bool { false }

        override func draw(_ dirtyRect: NSRect) {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                Self.draw(caps, x: 0, midY: bounds.midY, height: height, radius: radius,
                          fill: selected ? Paint.onSelection.withAlphaComponent(0.18) : fill ?? Self.fill, ink: selected ? Paint.onSelection : ink ?? Self.ink)
                guard chevron else { return }
                let mid = NSPoint(x: bounds.maxX - Self.chevronWidth / 2, y: bounds.midY)
                let path = NSBezierPath()
                path.move(to: NSPoint(x: mid.x - 2, y: mid.y + 4))
                path.line(to: NSPoint(x: mid.x + 2, y: mid.y))
                path.line(to: NSPoint(x: mid.x - 2, y: mid.y - 4))
                path.lineWidth = 1.5
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                (selected ? Paint.onSelection : Paint.secondary).setStroke()
                path.stroke()
            }
        }
    }

    /// What a row shows. A palette command: its name, then at the right a hint and its keys. A
    /// header: its sign (or the writer's logo) and its name, dimmed, a little lower. A block of the
    /// `/` menu: its marker in a column, its name, and its hint at the right.
    final class Cell: NSTableCellView {
        enum Kind { case command, header, block }
        private let kind: Kind
        let sign = NSTextField(labelWithString: "")
        let logo = NSImageView()
        let name = NSTextField(labelWithString: "")
        let hint = NSTextField(labelWithString: "")
        let caps = KeyCaps()

        init(_ kind: Kind) {
            self.kind = kind
            super.init(frame: .zero)
            name.font = kind == .header ? .systemFont(ofSize: 13, weight: .semibold) : .systemFont(ofSize: 14)
            name.lineBreakMode = .byTruncatingTail
            name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            hint.font = .systemFont(ofSize: 12)
            hint.alignment = .right
            hint.setContentCompressionResistancePriority(.required, for: .horizontal)
            caps.setContentCompressionResistancePriority(.required, for: .horizontal)
            caps.setContentHuggingPriority(.required, for: .horizontal)
            sign.font = kind == .block ? Paint.marker : .systemFont(ofSize: 12, weight: .bold)
            sign.alignment = kind == .block ? .left : .center
            for view in [sign, logo, name, hint, caps] as [NSView] {
                view.translatesAutoresizingMaskIntoConstraints = false
                addSubview(view)
            }
            textField = name
            switch kind {
            case .command:
                NSLayoutConstraint.activate([
                    name.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
                    name.centerYAnchor.constraint(equalTo: centerYAnchor),
                    hint.leadingAnchor.constraint(greaterThanOrEqualTo: name.trailingAnchor, constant: 8),
                    caps.leadingAnchor.constraint(equalTo: hint.trailingAnchor, constant: 8),
                    caps.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
                    caps.centerYAnchor.constraint(equalTo: centerYAnchor),
                    hint.firstBaselineAnchor.constraint(equalTo: name.firstBaselineAnchor),
                ])
            case .header:
                NSLayoutConstraint.activate([
                    sign.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
                    sign.widthAnchor.constraint(equalToConstant: 16),
                    sign.firstBaselineAnchor.constraint(equalTo: name.firstBaselineAnchor),
                    logo.centerXAnchor.constraint(equalTo: sign.centerXAnchor),
                    logo.centerYAnchor.constraint(equalTo: name.centerYAnchor),
                    logo.widthAnchor.constraint(equalToConstant: 13),
                    logo.heightAnchor.constraint(equalToConstant: 13),
                    name.leadingAnchor.constraint(equalTo: sign.trailingAnchor, constant: 8),
                    name.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
                    // The space above a header is in its top: it sits on the rows it heads.
                    name.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 5),
                ])
            case .block:
                NSLayoutConstraint.activate([
                    sign.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
                    sign.widthAnchor.constraint(equalToConstant: 30),
                    sign.firstBaselineAnchor.constraint(equalTo: name.firstBaselineAnchor),
                    name.leadingAnchor.constraint(equalTo: sign.trailingAnchor, constant: 10),
                    name.centerYAnchor.constraint(equalTo: centerYAnchor),
                    hint.leadingAnchor.constraint(greaterThanOrEqualTo: name.trailingAnchor, constant: 8),
                    hint.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
                    hint.firstBaselineAnchor.constraint(equalTo: name.firstBaselineAnchor),
                ])
            }
            paint()
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override var allowsVibrancy: Bool { false }

        override var backgroundStyle: NSView.BackgroundStyle {
            didSet { paint() }
        }

        private func paint() {
            let selected = backgroundStyle == .emphasized && kind != .header
            name.textColor = kind == .header ? Paint.secondary : selected ? Paint.onSelection : Paint.text
            hint.textColor = selected ? Paint.onSelection.withAlphaComponent(0.8) : Paint.secondary
            sign.textColor = selected ? Paint.onSelection.withAlphaComponent(0.7) : Paint.secondary
            caps.selected = selected
        }
    }

    /// The writer's logo, 13 pt: drawn shapes standing in for the brands, no image files. Claude
    /// Code's mascot in its pixels (see Clawd.swift); Codex's rounded square with a prompt, in the dimmed colour.
    static func logo(_ writer: AgentCommand.Writer) -> NSImage {
        let image = NSImage(size: NSSize(width: 13, height: 13), flipped: true) { bounds in
            let scale: CGFloat = 13.0 / 14
            func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x * scale, y: y * scale) }
            let path = NSBezierPath()
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            switch writer {
            case .claude:
                Clawd.draw(in: bounds, flipped: true)
                return true
            case .codex:
                path.appendRoundedRect(NSRect(x: 0.75, y: 0.75, width: 11.5, height: 11.5), xRadius: 3, yRadius: 3)
                path.move(to: point(4, 4.6))
                path.line(to: point(6.4, 7))
                path.line(to: point(4, 9.4))
                path.move(to: point(7.6, 9.6))
                path.line(to: point(10.2, 9.6))
                path.lineWidth = 1.2
                Paint.secondary.setStroke()
            }
            path.stroke()
            return true
        }
        image.accessibilityDescription = writer == .claude ? "Claude" : "Codex"
        return image
    }

    // MARK: The palette on screen

    /// Its caret is the theme's. The editor of a field is the window's, and set again each time the field takes the keys.
    private final class Field: NSTextField {
        override func becomeFirstResponder() -> Bool {
            let became = super.becomeFirstResponder()
            (currentEditor() as? NSTextView)?.insertionPointColor = Theme.caret
            return became
        }
    }

    /// A floating panel at the caret: a search field, the commands under their section headers,
    /// each with its keys, and a footer: at the left what a command acts on, at the right what
    /// Return does (the selected command's name, or Go) and Close, each word before its key. It
    /// takes the keys while it is shown; a click elsewhere closes it. Go to Section… turns it into
    /// the list of the text's headings, with "Go to Section" in the field: typing filters and
    /// completes in grey, ⇥ takes the completion, Return goes, ⌫ in an empty field comes back to
    /// the commands.
    package final class Palette: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
        enum Row {
            case header(Section)
            case command(Command)
            case heading(Int)
        }

        private let commands: [Command]
        private let headings: [HeadingShape]
        private let parents: [String?]
        /// The heading of the part the caret is in, selected when the list of sections opens.
        private let currentHeading: Int?
        private var rows: [Row] = []
        /// How many lines the selection covers; 0 with no selection.
        private let selectedLines: Int
        package private(set) var inSections = false
        /// Levels typed after the table of contents' name (`toc h1-h4`), for its pick.
        package private(set) var typedLevels: [Int]?
        var pick: ((Command) -> Void)?
        var goTo: ((HeadingShape) -> Void)?
        package let field: NSTextField = Field()
        package let table = NSTableView()
        private let scroll = NSScrollView()
        private let note = NSTextField(labelWithString: "No command matches.")
        private let glass = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil) ?? NSImage())
        private let chip = Box(radius: 6, fill: Paint.back, border: Paint.border)
        private let chipName = NSTextField(labelWithString: "Go to Section")
        package let ghost = NSTextField(labelWithString: "")
        private let hint = NSTextField(labelWithString: "")
        private let footer = NSStackView()
        /// The footer's pairs, each its word then its key: Complete ⇥, what Return does, Back ⌫, Close esc.
        private let returnName = NSTextField(labelWithString: "")
        private lazy var completePair = Self.pair("Complete", "\u{21E5}")
        private lazy var returnPair = Self.pair(returnName, "\u{21B5}", primary: true)
        private lazy var backPair = Self.pair("Back", "\u{232B}")
        private let divider = Box(radius: 0, fill: Paint.strong)
        private lazy var closePair = Self.pair("Close", "esc")
        private var fieldAfterGlass: NSLayoutConstraint?
        private var fieldAfterChip: NSLayoutConstraint?
        private var listHeight: NSLayoutConstraint?
        /// The list's height when there is room for it: every row, up to about twelve.
        private var wantedList: CGFloat = 0
        private var resignObserver: Any?
        /// The caret on screen, and whether the panel hangs under it or stands over it.
        private var anchor = NSRect.zero
        private var below = true

        private static let width: CGFloat = 440
        private static let padding: CGFloat = 8
        private static let fieldHeight: CGFloat = 36
        private static let footerHeight: CGFloat = 37
        private static let rowHeight: CGFloat = 34
        private static let headerHeight: CGFloat = 32
        private static let maxList: CGFloat = 9 * rowHeight + 3 * headerHeight

        package init(commands: [Command], headings: [HeadingShape], current: Int?, selectedLines: Int, sections: Bool) {
            self.commands = commands
            self.headings = headings
            parents = Contents.parents(headings)
            currentHeading = current
            self.selectedLines = selectedLines
            inSections = sections
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        /// What the list shows now, commands or sections, in order. For the checks.
        package var titles: [String] {
            rows.compactMap {
                switch $0 {
                case .command(let command): return command.title
                case .heading(let index): return headings[index].title
                case .header: return nil
                }
            }
        }
        package var headers: [String] { rows.compactMap { if case .header(let section) = $0 { return section.title } else { return nil } } }
        package var selectedTitle: String? {
            guard rows.indices.contains(table.selectedRow) else { return nil }
            switch rows[table.selectedRow] {
            case .command(let command): return command.title
            case .heading(let index): return headings[index].title
            case .header: return nil
            }
        }
        /// The hint at the right of the selected row: the levels of a table of contents, a section's parent.
        package var selectedHint: String? {
            guard rows.indices.contains(table.selectedRow) else { return nil }
            switch rows[table.selectedRow] {
            case .command(let command): return command.hint
            case .heading(let index): return parents[index].map { "in \($0)" }
            case .header: return nil
            }
        }
        /// What the footer shows, left to right: the scope, then each pair shown as its word and key ("Bold ↵", "Close esc").
        package var footerText: [String] {
            [hint.stringValue] + footer.arrangedSubviews.filter { !$0.isHidden }.compactMap { pair in
                let views = (pair as? NSStackView)?.arrangedSubviews ?? []
                guard let word = views.first as? NSTextField, let key = views.last as? KeyCaps else { return nil }
                return "\(word.stringValue) \(key.caps.joined())"
            }
        }
        /// The height of the footer's keys, for the checks.
        package var footerKeyHeight: CGFloat { (closePair.arrangedSubviews.last as? KeyCaps)?.height ?? 0 }

        /// What a command acts on, in words: the caret, a selection within one line, or several lines.
        package static func scope(selectedLines: Int) -> String {
            switch selectedLines {
            case 0: return "At the caret"
            case 1: return "On the selection"
            default: return "On \(selectedLines) lines"
            }
        }

        /// How many lines `range` covers in `text`: 0 for a caret. A last line break selected
        /// (a line picked whole) does not start another line.
        package static func lines(in range: NSRange, of text: NSString) -> Int {
            guard range.length > 0 else { return 0 }
            var selected = text.substring(with: range)
            if selected.hasSuffix("\n") { selected.removeLast() }
            return selected.components(separatedBy: "\n").count
        }

        /// A footer pair: its word, then its key, 16 pt high. The Return pair is in the label colour, medium weight.
        private static func pair(_ word: String, _ key: String) -> NSStackView {
            pair(NSTextField(labelWithString: word), key, primary: false)
        }

        private static func pair(_ text: NSTextField, _ key: String, primary: Bool) -> NSStackView {
            text.font = .systemFont(ofSize: 12, weight: primary ? .medium : .regular)
            text.textColor = primary ? Paint.text : Paint.secondary
            text.lineBreakMode = .byTruncatingTail
            text.setContentCompressionResistancePriority(primary ? .defaultLow : .required, for: .horizontal)
            let caps = KeyCaps()
            caps.height = 16
            caps.radius = 4
            caps.caps = [key]
            if primary {
                caps.ink = Paint.text
                caps.fill = Paint.strong
            }
            caps.setContentCompressionResistancePriority(.required, for: .horizontal)
            caps.setContentHuggingPriority(.required, for: .horizontal)
            let pair = NSStackView(views: [text, caps])
            pair.spacing = 6
            return pair
        }

        /// The grey completion after what is typed, if any.
        package var completion: String? { ghost.isHidden ? nil : String(ghost.stringValue.dropFirst(field.stringValue.count)) }
        package var isShown: Bool { view.window?.isVisible == true }
        package var panel: NSWindow? { view.window }

        private func command(at row: Int) -> Command? {
            guard rows.indices.contains(row), case .command(let command) = rows[row] else { return nil }
            return command
        }

        private func isPickable(_ row: Int) -> Bool {
            guard rows.indices.contains(row) else { return false }
            if case .header = rows[row] { return false }
            return true
        }

        package override func loadView() {
            let root = Box(radius: 14, fill: Paint.back, border: Paint.border)
            let well = Box(radius: 9, fill: Paint.field)
            glass.symbolConfiguration = .init(pointSize: 13, weight: .medium)
            glass.contentTintColor = Paint.secondary
            for text in [field, ghost] {
                text.isBordered = false
                text.isBezeled = false
                text.drawsBackground = false
                text.font = .systemFont(ofSize: 14)
                text.cell?.isScrollable = true
                text.cell?.wraps = false
            }
            field.focusRingType = .none
            field.textColor = Paint.text
            field.delegate = self
            ghost.textColor = Paint.secondary
            ghost.isHidden = true
            chipName.font = .systemFont(ofSize: 12, weight: .medium)
            chipName.textColor = Paint.text
            chipName.translatesAutoresizingMaskIntoConstraints = false
            // The chip hugs its name; the field takes the rest.
            chipName.setContentHuggingPriority(.required, for: .horizontal)
            chipName.setContentCompressionResistancePriority(.required, for: .horizontal)
            field.setContentHuggingPriority(.defaultLow, for: .horizontal)
            ghost.setContentHuggingPriority(.defaultLow, for: .horizontal)
            ghost.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            glass.setContentHuggingPriority(.required, for: .horizontal)
            chip.addSubview(chipName)

            table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("command")))
            table.headerView = nil
            table.intercellSpacing = .zero
            table.style = .plain
            table.backgroundColor = .clear
            table.dataSource = self
            table.delegate = self
            table.target = self
            table.action = #selector(clicked(_:))
            table.refusesFirstResponder = true
            scroll.documentView = table
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            // The scrollbar overlays the rows so they keep the panel's full width.
            scroll.scrollerStyle = .overlay
            scroll.drawsBackground = false
            note.font = .systemFont(ofSize: 14)
            note.textColor = Paint.secondary

            let rule = Box(radius: 0, fill: Paint.rule)
            hint.font = .systemFont(ofSize: 12)
            hint.textColor = Paint.secondary
            hint.setContentCompressionResistancePriority(.required, for: .horizontal)
            footer.orientation = .horizontal
            footer.spacing = 10
            divider.translatesAutoresizingMaskIntoConstraints = false
            for view in [completePair, returnPair, backPair, divider, closePair] { footer.addArrangedSubview(view) }
            returnName.wantsLayer = true
            for view in [well, glass, chip, ghost, field, scroll, note, rule, hint, footer] as [NSView] {
                view.translatesAutoresizingMaskIntoConstraints = false
                root.addSubview(view)
            }
            let pad = Self.padding
            let list = scroll.heightAnchor.constraint(equalToConstant: 0)
            listHeight = list
            fieldAfterGlass = field.leadingAnchor.constraint(equalTo: glass.trailingAnchor, constant: 8)
            fieldAfterChip = field.leadingAnchor.constraint(equalTo: chip.trailingAnchor, constant: 8)
            NSLayoutConstraint.activate([
                root.widthAnchor.constraint(equalToConstant: Self.width),
                well.topAnchor.constraint(equalTo: root.topAnchor, constant: pad),
                well.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: pad),
                well.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -pad),
                well.heightAnchor.constraint(equalToConstant: Self.fieldHeight),
                glass.leadingAnchor.constraint(equalTo: well.leadingAnchor, constant: 10),
                glass.centerYAnchor.constraint(equalTo: well.centerYAnchor),
                chip.leadingAnchor.constraint(equalTo: well.leadingAnchor, constant: 6),
                chip.centerYAnchor.constraint(equalTo: well.centerYAnchor),
                chip.heightAnchor.constraint(equalToConstant: 24),
                chipName.leadingAnchor.constraint(equalTo: chip.leadingAnchor, constant: 8),
                chipName.trailingAnchor.constraint(equalTo: chip.trailingAnchor, constant: -8),
                chipName.centerYAnchor.constraint(equalTo: chip.centerYAnchor),
                field.trailingAnchor.constraint(equalTo: well.trailingAnchor, constant: -10),
                field.centerYAnchor.constraint(equalTo: well.centerYAnchor),
                // The completion lies under the field, in the same place and font: what is typed covers its start.
                ghost.leadingAnchor.constraint(equalTo: field.leadingAnchor),
                ghost.trailingAnchor.constraint(equalTo: field.trailingAnchor),
                ghost.centerYAnchor.constraint(equalTo: field.centerYAnchor),
                scroll.topAnchor.constraint(equalTo: well.bottomAnchor),
                scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: pad),
                scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -pad),
                list,
                note.leadingAnchor.constraint(equalTo: scroll.leadingAnchor, constant: 10),
                note.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
                rule.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 6),
                rule.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
                rule.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
                rule.heightAnchor.constraint(equalToConstant: 1),
                hint.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
                hint.leadingAnchor.constraint(equalTo: rule.leadingAnchor, constant: 8),
                footer.leadingAnchor.constraint(greaterThanOrEqualTo: hint.trailingAnchor, constant: 10),
                footer.topAnchor.constraint(equalTo: rule.bottomAnchor, constant: 7),
                footer.trailingAnchor.constraint(equalTo: rule.trailingAnchor, constant: -4),
                footer.heightAnchor.constraint(equalToConstant: 20),
                divider.widthAnchor.constraint(equalToConstant: 1),
                divider.heightAnchor.constraint(equalToConstant: 12),
                // A long name ends with an ellipsis before it pushes on the scope.
                returnName.widthAnchor.constraint(lessThanOrEqualToConstant: 200),
            ])
            view = root
            showMode()
            filter("")
        }

        /// The field, the footer and the list for the mode: the commands, or the sections.
        private func showMode() {
            glass.isHidden = inSections
            chip.isHidden = !inSections
            fieldAfterGlass?.isActive = !inSections
            fieldAfterChip?.isActive = inSections
            let placeholder = inSections ? "Section\u{2026}" : "Format or table command\u{2026}"
            field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
                .font: NSFont.systemFont(ofSize: 14), .foregroundColor: Paint.secondary,
            ])
            note.stringValue = inSections ? "No section matches." : "No command matches."
            // The name changes mode at once, never fading from a command to Go.
            returnName.stringValue = ""
        }

        /// From the commands to the sections: the field empties, the heading the caret is in is selected.
        package func enterSections(typing query: String = "") {
            guard !headings.isEmpty else { return NSSound.beep() }
            inSections = true
            field.stringValue = query
            showMode()
            filter(query)
            view.window?.makeFirstResponder(field)
            moveCaretToEnd()
        }

        /// Back to the commands, the field empty.
        private func leaveSections() {
            inSections = false
            field.stringValue = ""
            showMode()
            filter("")
        }

        private func moveCaretToEnd() {
            guard let editor = field.currentEditor() else { return }
            editor.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
        }

        /// Shows the palette in its own panel, at `caret` (on screen), over `window`, the keys in its field.
        func show(at caret: NSRect, over window: NSWindow) {
            let panel = Panel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 100),
                              styleMask: [.borderless], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = true
            panel.contentView = view
            panel.palette = self
            anchor = caret
            window.addChildWindow(panel, ordered: .above)
            place()
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(field)
            // A click elsewhere, another window or app: it closes, as a menu would.
            resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel,
                                                                    queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.close(giveBack: false) }
            }
        }

        /// Under the caret, its left edge a little before it, inside the window; over the caret when
        /// there is more room there. It keeps that side as the list grows and shrinks. The list is
        /// cut to the room on that side of the screen, so the field and the footer always show.
        private func place() {
            guard let panel = view.window else { return }
            let chrome = Self.padding * 2 + Self.fieldHeight + Self.footerHeight
            let screen = panel.parent?.screen?.visibleFrame ?? panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .infinite
            let window = panel.parent?.frame ?? screen
            let below = anchor.minY - 4 - screen.minY, above = screen.maxY - anchor.maxY - 4
            if !panel.isVisible { self.below = below >= chrome + wantedList || below >= above }
            let list = max(Self.rowHeight, min(wantedList, (self.below ? below : above) - chrome))
            listHeight?.constant = list
            let height = chrome + list
            var origin = NSPoint(x: anchor.minX - 20, y: self.below ? anchor.minY - 4 - height : anchor.maxY + 4)
            origin.x = max(window.minX + 8, min(origin.x, window.maxX - 8 - Self.width))
            origin.x = max(screen.minX, min(origin.x, screen.maxX - Self.width))
            origin.y = max(screen.minY, min(origin.y, screen.maxY - height))
            // Over the caret, it grows up from where it stands: its bottom stays.
            panel.setFrame(NSRect(origin: origin, size: NSSize(width: Self.width, height: height)), display: true)
            panel.invalidateShadow()
            view.layoutSubtreeIfNeeded()
            if table.selectedRow >= 0 { table.scrollRowToVisible(table.selectedRow) }
        }

        /// Closes it. `giveBack`: the keys go back to the text, as after Escape or a pick. Not after
        /// a click elsewhere: that click put them where it wanted.
        package func close(giveBack: Bool) {
            if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
            resignObserver = nil
            if Commands.shown === self { Commands.shown = nil }
            guard let panel = view.window, panel.isVisible else { return }
            let parent = panel.parent
            parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            guard giveBack, let parent, let owner = Commands.owner, owner.window === parent else { return }
            parent.makeKey()
            parent.makeFirstResponder(owner)
        }

        private func filter(_ query: String) {
            if inSections {
                filterSections(query)
            } else {
                filterCommands(query)
            }
            let full = rows.reduce(CGFloat(0)) { $0 + height(of: $1) }
            wantedList = rows.isEmpty ? Self.rowHeight : min(full, Self.maxList)
            listHeight?.constant = wantedList
            note.isHidden = !rows.isEmpty
            scroll.isHidden = rows.isEmpty
            updateGhost()
            updateHint()
            if view.window != nil { place() }
        }

        private func filterCommands(_ query: String) {
            // "go to " and a name: straight to the sections, the name typed there.
            let folded = query.lowercased()
            if folded.hasPrefix("go to "), !headings.isEmpty {
                let rest = String(query.dropFirst(6))
                inSections = true
                field.stringValue = rest
                showMode()
                filterSections(rest)
                moveCaretToEnd()
                return
            }
            let split = Contents.splitLevels(query)
            typedLevels = nil
            var found: [Command] = []
            for var command in commands {
                if command.isContents, let levels = split.levels,
                   Commands.matches(split.words, title: command.title, aliases: command.aliases) {
                    command.hint = Contents.label(levels)
                    typedLevels = levels
                    found.append(command)
                } else if Commands.matches(query, title: command.title, aliases: command.aliases) {
                    found.append(command)
                }
            }
            rows = Section.allCases.flatMap { section -> [Row] in
                let these = found.filter { $0.section == section }
                return these.isEmpty ? [] : [.header(section)] + these.map { .command($0) }
            }
            table.reloadData()
            // From the top, so the first header shows: laid out first, or the list scrolls in a clip of no height.
            view.layoutSubtreeIfNeeded()
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
            // The first command is selected; with nothing typed, the first one on the text, so ⌘K then
            // Return never sends to an agent by mistake.
            // Typed, a command on the text that matches comes before the Agent row too; the Agent row
            // is chosen only when nothing else matches what was typed, never on an empty search.
            let firstOnText = rows.firstIndex { if case .command(let c) = $0 { return c.section != .agent } else { return false } }
            let anyCommand = query.isEmpty ? nil : rows.firstIndex(where: { if case .command = $0 { return true } else { return false } })
            if let first = firstOnText ?? anyCommand {
                select(first)
            }
        }

        private func filterSections(_ query: String) {
            let matching = headings.indices.filter { Commands.matches(query, title: headings[$0].title, aliases: []) }
            rows = matching.map { .heading($0) }
            table.reloadData()
            view.layoutSubtreeIfNeeded()
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
            guard !rows.isEmpty else { return }
            // A name that starts with what is typed comes first, so its rest can show in grey.
            let fold: (String) -> String = { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
            let typed = fold(query.trimmingCharacters(in: .whitespaces))
            if typed.isEmpty {
                let at = currentHeading.flatMap { current in matching.firstIndex(of: current) } ?? 0
                select(at)
            } else {
                select(matching.firstIndex { fold(headings[$0].title).hasPrefix(typed) } ?? 0)
            }
        }

        /// The rest of the selected section's name, in grey after what is typed, when the name starts with it.
        private func updateGhost() {
            let typed = field.stringValue
            guard inSections, !typed.isEmpty, rows.indices.contains(table.selectedRow),
                  case .heading(let index) = rows[table.selectedRow] else { return ghost.isHidden = true }
            let title = headings[index].title
            let fold: (String) -> String = { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
            guard fold(title).hasPrefix(fold(typed)), title.count > typed.count else { return ghost.isHidden = true }
            let shown = NSMutableAttributedString(string: typed, attributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.clear])
            shown.append(NSAttributedString(string: String(title.dropFirst(typed.count)),
                                            attributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: Paint.secondary]))
            ghost.attributedStringValue = shown
            ghost.isHidden = false
        }

        /// The footer for what is shown now: the scope or the count of sections at the left; at the
        /// right what Return does, Complete only with a grey completion, Back only in an empty field.
        private func updateHint() {
            let name: String?
            if inSections {
                let count = rows.count
                hint.stringValue = count == 1 ? "1 section" : "\(count) sections"
                name = rows.isEmpty ? nil : "Go"
                completePair.isHidden = completion?.isEmpty != false
                backPair.isHidden = !field.stringValue.isEmpty
            } else {
                hint.stringValue = Self.scope(selectedLines: selectedLines)
                name = command(at: table.selectedRow)?.title
                completePair.isHidden = true
                backPair.isHidden = true
            }
            returnPair.isHidden = name == nil
            divider.isHidden = returnPair.isHidden && completePair.isHidden && backPair.isHidden
            guard let name, name != returnName.stringValue else { return }
            // From one command to the next, the name fades over; not when it first shows, nor with Reduce Motion.
            if !returnName.stringValue.isEmpty, viewIfLoaded?.window?.isVisible == true,
               !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = 0.12
                returnName.layer?.add(fade, forKey: "name")
            }
            returnName.stringValue = name
        }

        /// ⇥: the completion is taken, the list narrows to what it names.
        private func complete() {
            guard completion?.isEmpty == false, rows.indices.contains(table.selectedRow),
                  case .heading(let index) = rows[table.selectedRow] else { return NSSound.beep() }
            // The name as the heading writes it, its capitals too.
            field.stringValue = headings[index].title
            filter(field.stringValue)
            moveCaretToEnd()
        }

        private func height(of row: Row) -> CGFloat {
            if case .header = row { return Self.headerHeight } else { return Self.rowHeight }
        }

        package func controlTextDidChange(_ notification: Notification) {
            filter(field.stringValue)
        }

        package func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)): move(by: -1)
            case #selector(NSResponder.moveDown(_:)): move(by: 1)
            case #selector(NSResponder.insertNewline(_:)): pickRow(table.selectedRow)
            case #selector(NSResponder.cancelOperation(_:)): close(giveBack: true)
            case #selector(NSResponder.insertTab(_:)):
                guard inSections else { return false }
                complete()
            case #selector(NSResponder.deleteBackward(_:)):
                guard inSections, field.stringValue.isEmpty else { return false }
                leaveSections()
            default: return false
            }
            return true
        }

        private func pickRow(_ row: Int) {
            guard rows.indices.contains(row) else { return NSSound.beep() }
            switch rows[row] {
            case .command(let command):
                if command.opens { return enterSections() }
                pick?(command)
            case .heading(let index):
                goTo?(headings[index])
            case .header:
                NSSound.beep()
            }
        }

        /// To the next row up or down, over the headers.
        private func move(by step: Int) {
            var row = table.selectedRow + step
            while rows.indices.contains(row), !isPickable(row) { row += step }
            guard rows.indices.contains(row) else {
                // At the top, the header of the first section comes into view with it.
                if step < 0 { table.scrollRowToVisible(0) }
                return
            }
            select(row)
            updateGhost()
            updateHint()
        }

        private func select(_ row: Int) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            if row == 1 { table.scrollRowToVisible(0) }
            table.scrollRowToVisible(row)
        }

        @objc private func clicked(_ sender: Any?) {
            guard isPickable(table.clickedRow) else { return }
            pickRow(table.clickedRow)
        }

        package func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        package func tableViewSelectionDidChange(_ notification: Notification) { updateHint() }

        package func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { height(of: rows[row]) }

        package func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { isPickable(row) }

        package func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { RowView(radius: 8) }

        package func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            switch rows[row] {
            case .header(let section):
                let cell = Cell(.header)
                cell.name.stringValue = section.title
                cell.sign.stringValue = section.sign
                if section == .agent, let writer = commands.first(where: { $0.section == .agent })?.agent?.writer {
                    cell.logo.image = Commands.logo(writer)
                }
                return cell
            case .command(let command):
                let cell = Cell(.command)
                cell.name.stringValue = command.title
                cell.hint.stringValue = command.hint ?? ""
                cell.caps.caps = Commands.caps(command.keys)
                cell.caps.chevron = command.opens
                return cell
            case .heading(let index):
                let cell = Cell(.command)
                cell.name.stringValue = headings[index].title
                cell.hint.stringValue = parents[index].map { "in \($0)" } ?? ""
                return cell
            }
        }
    }

    /// The palette's panel: it takes the keys, so its field does. ⌘K there closes it, as ⌘K in the
    /// text opens it.
    final class Panel: NSPanel {
        weak var palette: Palette?
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers == "k" {
                palette?.close(giveBack: true)
                return true
            }
            return super.performKeyEquivalent(with: event)
        }
    }

    // MARK: The `/` menu's list

    /// The blocks under the `/`, in a panel that never takes the keys: the text keeps them, and the
    /// `/` menu moves the selection. A marker column, then the name.
    @MainActor package final class BlockList: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        package let panel: NSPanel
        package let table = Mention.Table()
        /// What the panel holds, or the page itself in a terminal pane.
        private let back = Box(radius: 12, fill: Paint.back, border: Paint.border)
        private let scroll = NSScrollView()
        private let note = NSTextField(labelWithString: "")
        private var rows: [Block] = []
        private var resignObserver: Any?
        var pick: ((Int) -> Void)?
        private static let width: CGFloat = 280
        private static let padding: CGFloat = 6
        /// 15 rows in the height 12 took at 32: the list has no scroller to reach the others.
        private static let rowHeight: CGFloat = 26

        init(inPage: Bool = false) {
            panel = Mention.Panel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 40),
                                  styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            super.init()
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = true
            back.frame = NSRect(origin: .zero, size: panel.frame.size)
            if !inPage { panel.contentView = back }
            table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("block")))
            table.headerView = nil
            table.rowHeight = Self.rowHeight
            table.intercellSpacing = .zero
            table.style = .plain
            table.backgroundColor = .clear
            table.dataSource = self
            table.delegate = self
            table.refusesFirstResponder = true
            table.clicked = { [weak self] row in self?.pick?(row) }
            scroll.documentView = table
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.scrollerStyle = .overlay
            scroll.drawsBackground = false
            scroll.frame = back.bounds.insetBy(dx: Self.padding, dy: Self.padding)
            scroll.autoresizingMask = [.width, .height]
            back.addSubview(scroll)
            note.font = .systemFont(ofSize: 14)
            note.textColor = Paint.secondary
            note.lineBreakMode = .byTruncatingTail
            note.frame = NSRect(x: Self.padding + 10, y: Self.padding + 7, width: Self.width - 2 * Self.padding - 20, height: 18)
            note.autoresizingMask = [.width]
            back.addSubview(note)
        }

        /// Shows these blocks, the first one selected, or the note when there is none. The block
        /// selected stays selected while it still matches.
        func show(_ blocks: [Block], note text: String?) {
            let keep = rows.indices.contains(table.selectedRow) ? rows[table.selectedRow].title : nil
            rows = blocks
            table.reloadData()
            note.stringValue = text ?? ""
            note.isHidden = text == nil
            scroll.isHidden = text != nil
            let height = (text != nil ? Self.rowHeight : CGFloat(rows.count) * Self.rowHeight) + 2 * Self.padding
            var frame = panel.frame
            frame.origin.y += frame.height - height
            frame.size = NSSize(width: Self.width, height: height)
            panel.setFrame(frame, display: true)
            panel.invalidateShadow()
            guard !rows.isEmpty else { return }
            select(keep.flatMap { kept in rows.firstIndex { $0.title == kept } } ?? 0)
        }

        /// Puts the panel under the character at `anchor`, its markers under it, or over it when there
        /// is no room below. `closing` runs when the window stops being key.
        func place(at anchor: Int, in view: EditorTextView, closing: @escaping () -> Void) {
            guard let window = view.window, let layout = view.layoutManager else { return }
            if view.inPage { return view.putInPage(back, size: panel.frame.size, under: view.lineRect(at: anchor)) }
            if panel.parent !== window {
                window.addChildWindow(panel, ordered: .above)
                resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window,
                                                                        queue: .main) { _ in
                    MainActor.assumeIsolated { closing() }
                }
            }
            let glyph = layout.glyphIndexForCharacter(at: anchor)
            let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let x = layout.location(forGlyphAt: glyph).x
            let local = NSRect(x: line.minX + x, y: line.minY, width: 1, height: line.height)
                .offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
            let at = window.convertToScreen(view.convert(local, to: nil))
            let size = panel.frame.size
            let screen = window.screen?.visibleFrame ?? .infinite
            var origin = NSPoint(x: at.minX - Self.padding - 10, y: at.minY - size.height - 4)
            if origin.y < screen.minY { origin.y = at.maxY + 4 }
            origin.x = max(screen.minX, min(origin.x, screen.maxX - size.width))
            panel.setFrameOrigin(origin)
            if !panel.isVisible { panel.orderFront(nil) }
        }

        func hide() {
            if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
            resignObserver = nil
            if panel.contentView !== back { return back.removeFromSuperview() }
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }

        func move(by step: Int) {
            guard !rows.isEmpty else { return }
            select(min(max(table.selectedRow + step, 0), rows.count - 1))
        }

        private func select(_ row: Int) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }

        package func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        package func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { RowView(radius: 7) }

        package func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let cell = Cell(.block)
            cell.sign.stringValue = rows[row].marker
            cell.name.stringValue = rows[row].title
            cell.hint.stringValue = rows[row].hint ?? ""
            return cell
        }
    }
}

/// The palette's Agent row, given by the host app, which sends the user's edits to an agent: the
/// agent it would go to, its keys, and what it runs.
public struct AgentCommand {
    public enum Writer {
        case claude, codex
    }

    /// Who last wrote the file, as far as the host knows; nil when it does not.
    public var writer: Writer?
    /// The keys of the host's own menu item, as macOS writes them: "⇧⌘D".
    public var keys: String
    public var run: () -> Void

    public init(writer: Writer?, keys: String, run: @escaping () -> Void) {
        self.writer = writer
        self.keys = keys
        self.run = run
    }

    var title: String {
        switch writer {
        case .claude: return "Send My Edits to Claude"
        case .codex: return "Send My Edits to Codex"
        case nil: return "Send My Edits to Agent…"
        }
    }
}

/// A row the host app adds to the palette, in the Agent section after Send to Agent: "Review Edits". Or last,
/// under View: "Settings…". Given only while it can run.
public struct HostCommand {
    public var title: String
    /// The keys of the host's own menu item, as macOS writes them: "⌥⌘R".
    public var keys: String
    /// Other words that find it.
    public var aliases: [String]
    public var underView: Bool
    public var run: () -> Void

    public init(title: String, keys: String, aliases: [String] = [], underView: Bool = false, run: @escaping () -> Void) {
        self.title = title
        self.keys = keys
        self.aliases = aliases
        self.underView = underView
        self.run = run
    }
}

// MARK: The `/` menu on screen

/// The list `/` opened: the blocks to insert, under the `/`, filtered by what is typed after it.
/// Built like `Mention`, in its panel: the keyboard stays in the text, ↑ ↓ move, Return or a click
/// picks, Escape closes and leaves the text as typed.
@MainActor
package final class Slash {
    /// Where the `/` is in the text.
    package let anchor: Int
    /// Where what was typed after the `/` ends.
    private var end: Int
    /// The length of the text at the last edit seen.
    private var length: Int
    private weak var view: EditorTextView?
    /// What the list shows now, in order.
    package private(set) var rows: [Commands.Block] = []
    package let list: Commands.BlockList

    package var titles: [String] { rows.map(\.title) }
    package var selectedTitle: String? { rows.indices.contains(list.table.selectedRow) ? rows[list.table.selectedRow].title : nil }

    init(view: EditorTextView, anchor: Int, end: Int) {
        self.view = view
        self.anchor = anchor
        self.end = end
        list = Commands.BlockList(inPage: view.inPage)
        length = view.textStorage?.length ?? 0
        list.pick = { [weak self] row in self?.pick(row) }
    }

    /// Brings the list in line with the text, as `Mention.refresh` does. It ends when the caret
    /// leaves what follows the `/`, the `/` goes, a line break is typed, it starts with a blank, or
    /// a blank follows text that matches nothing.
    func refresh() {
        guard let view, let storage = view.textStorage else { return close() }
        let text = storage.string as NSString
        let caret = view.selectedRange()
        guard caret.length == 0, end <= text.length, anchor < text.length, text.character(at: anchor) == 0x2F,
              caret.location > anchor, caret.location <= end
        else { return close() }
        let query = text.substring(with: NSRange(location: anchor + 1, length: end - anchor - 1))
        if query.contains(where: \.isNewline) || query.first?.isWhitespace == true || query.count > 40 { return close() }
        // `toc h1-h4`: the table of contents alone, at the levels typed. Else its row shows the
        // levels the headings call for.
        let split = Contents.splitLevels(query)
        let contents = Commands.contentsBlock
        if let levels = split.levels, Commands.matches(split.words, title: contents.title, aliases: contents.aliases) {
            var block = contents
            block.action = .contents(levels)
            block.hint = Contents.label(levels)
            rows = [block]
        } else {
            // Pictures, movies and drawings only when the host places their files.
            let media = view.addMedia != nil
            rows = Commands.blocks.filter {
                if case .media = $0.action, !media { return false }
                return Commands.matches(query, title: $0.title, aliases: $0.aliases)
            }.map { block in
                guard case .contents = block.action else { return block }
                var shown = block
                shown.hint = Contents.label(Contents.defaultLevels(view.content?.styledHeadings() ?? []))
                return shown
            }
        }
        if rows.isEmpty, query.last?.isWhitespace == true { return close() }
        list.show(rows, note: rows.isEmpty ? "No block matches." : nil)
        list.place(at: anchor, in: view) { [weak self] in self?.close() }
    }


    /// The text changed: typing inside what follows the `/` moves its end; any other edit ends it.
    func edited(_ range: NSRange, newLength: Int) {
        let delta = newLength - length
        length = newLength
        let replaced = range.length - delta
        if range.location >= anchor + 1, replaced >= 0, range.location + replaced <= end {
            end += delta
        } else {
            end = Int.max // closes at the next refresh
        }
    }

    /// Closes the list. The text stays as typed.
    package func close() {
        list.hide()
        if view?.slash === self { view?.slash = nil }
    }

    /// The keys the list takes while it is shown.
    func handle(_ selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
            guard !rows.isEmpty else { close(); return false }
            list.move(by: selector == #selector(NSResponder.moveUp(_:)) ? -1 : 1)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            guard rows.indices.contains(list.table.selectedRow) else { close(); return false }
            // `/table` alone on its line: Return goes on to make the table as it always has.
            if rows[list.table.selectedRow].action == .table, view?.slashTableChange() != nil {
                close()
                return false
            }
            pick(list.table.selectedRow)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            close()
            return true
        default:
            return false
        }
    }

    private func pick(_ row: Int) {
        guard let view, rows.indices.contains(row) else { return }
        let block = rows[row]
        let typed = NSRange(anchor..<end)
        close()
        view.window?.makeFirstResponder(view)
        view.insertBlock(block.action, replacing: typed)
    }
}

extension EditorTextView {
    /// After a typed `/`, not a pasted one: at the start of a line's content, in Markdown, outside
    /// code and front matter, it opens the `/` menu. As for `@`: styled at once up to 100 KB, above
    /// that the menu waits for the styling done off the main thread.
    func slashAfterTyping(_ typed: String?) {
        guard typed == "/", slash == nil, mention == nil, isEditable, !hasMarkedText(), let content, !content.isYAML else { return }
        let caret = selectedRange()
        guard caret.length == 0, caret.location > 0, Commands.slashStarts(at: caret.location - 1, in: string as NSString) else { return }
        let at = caret.location - 1
        if content.isStyled || (string as NSString).length <= TextContent.immediateLimit {
            startSlash(at: at)
        } else {
            content.whenStyled.append { [weak self] in self?.startSlash(at: at) }
        }
    }

    private func startSlash(at: Int) {
        let caret = selectedRange()
        guard slash == nil, caret.length == 0, caret.location > at, let content, !content.isYAML,
              let styled = content.styledTables(), at >= styled.body, at < styled.styles.count,
              styled.styles[at] & (Style.code.rawValue | Style.codeBlock.rawValue | Style.mono.rawValue) == 0,
              Commands.slashStarts(at: at, in: string as NSString)
        else { return }
        let started = Slash(view: self, anchor: at, end: caret.location)
        slash = started
        started.refresh()
    }

    /// A pick of the `/` menu: `typed`, the `/` and what follows it, goes and the block is made, one
    /// undo step. `/table` alone on its line takes the path of `/table` and Return, byte for byte.
    func insertBlock(_ action: Commands.Action, replacing typed: NSRange) {
        guard isEditable, !hasMarkedText() else { return }
        if case .contents(let levels) = action { return insertContents(levels: levels, replacing: typed) }
        if case .media(let kind) = action {
            guard takesMedia, mediaFits(replacing: typed) else { return NSSound.beep() }
            return requestMedia(.choose(kind), replacing: typed)
        }
        let text = string as NSString
        if action == .table {
            if let change = slashTableChange() { return apply(change) }
            guard let context = tableContext() else { return NSSound.beep() }
            guard let change = Commands.slash(.table, anchor: typed.location, end: NSMaxRange(typed), text: context.text,
                                              styled: (context.styles, context.tables, context.body))
            else { return NSSound.beep() }
            return apply(change)
        }
        guard let change = Commands.slash(action, anchor: typed.location, end: NSMaxRange(typed), text: text)
        else { return NSSound.beep() }
        apply(change)
    }

    /// What `/table` and Return make on the caret's line, if they make anything.
    func slashTableChange() -> TableEdit.Change? {
        guard let context = tableContext() else { return nil }
        return TableEdit.slashTable(selection: selectedRange(), text: context.text, styles: context.styles,
                                    tables: context.tables, body: context.body)
    }

    // MARK: ⌘K

    /// Format > Command…: the palette at the caret, or closed when it is shown. Return runs the
    /// command picked on this view, with the selection it had when ⌘K was pressed, as its menu
    /// item would; the Agent row runs what the host gave for it. Escape closes it and gives the
    /// keyboard back to the text.
    @objc package func showCommands(_ sender: Any?) {
        if let shown = Commands.shown, shown.isShown {
            shown.close(giveBack: true)
            return
        }
        showCommands(sections: false)
    }

    /// The palette at the caret: its commands, or (`sections`) straight on its list of sections.
    func showCommands(sections: Bool) {
        guard let content, let window else { return NSSound.beep() }
        // In YAML only the Agent row: the Markdown commands are off there.
        let agent = isEditable ? agentCommand?() : nil
        let host = isEditable ? hostCommands?() ?? [] : []
        guard !content.isYAML || ((agent != nil || !host.isEmpty) && !sections) else { return NSSound.beep() }
        let headings = content.isYAML ? [] : content.styledHeadings()
        guard !sections || !headings.isEmpty else { return NSSound.beep() }
        guard isEditable || sections else { return NSSound.beep() }
        slash?.close()
        mention?.close()
        let items = content.isYAML || !isEditable ? [] : Commands.paletteItems.filter { validateMenuItem($0) }
        var commands = Commands.commands(items, agent: agent, host: host)
        if headings.isEmpty { commands.removeAll { $0.opens } }
        for index in commands.indices where commands[index].isContents {
            commands[index].hint = Contents.label(Contents.defaultLevels(headings))
        }
        guard !commands.isEmpty || sections else { return NSSound.beep() }
        let caret = selectedRange().location
        let current = headings.lastIndex { $0.lineStart <= caret }
        let palette = Commands.Palette(commands: commands, headings: headings, current: current,
                                       selectedLines: Commands.Palette.lines(in: selectedRange(), of: string as NSString),
                                       sections: sections)
        palette.pick = { [weak self, weak palette] command in
            let levels = palette?.typedLevels
            palette?.close(giveBack: true)
            if let agent = command.agent { return agent.run() }
            if let host = command.host { return host.run() }
            if command.isContents {
                self?.window?.makeFirstResponder(self)
                self?.insertContents(levels: levels, replacing: nil)
                return
            }
            if let item = command.item { self?.runCommand(item) }
        }
        palette.goTo = { [weak self, weak palette] heading in
            palette?.close(giveBack: true)
            guard let self else { return }
            self.window?.makeFirstResponder(self)
            self.goToLine(at: heading.lineStart, animated: true)
        }
        _ = palette.view
        Commands.shown = palette
        Commands.owner = self
        palette.show(at: window.convertToScreen(convert(caretAnchor(), to: nil)), over: window)
    }

    /// A pick of the palette: its menu item's action, sent to this view as a click on the item
    /// sends it, if the item is on now. The keyboard goes back to the text first.
    package func runCommand(_ item: NSMenuItem) {
        window?.makeFirstResponder(self)
        guard let action = item.action, validateMenuItem(item) else { return NSSound.beep() }
        // Next Change and the like are the editor's, around the text: up the responder chain.
        NSApp.sendAction(action, to: responds(to: action) ? self : nil, from: item)
    }

    /// The caret, if it is on screen; otherwise the top middle of what is shown.
    private func caretAnchor() -> NSRect {
        let visible = visibleRect
        if let editor = enclosingScrollView as? PlainEditorView {
            let caret = editor.caretRect()
            if visible.intersects(caret) { return caret }
        }
        return NSRect(x: visible.midX, y: visible.minY + 4, width: 1, height: 1)
    }
}

extension PlainEditorView {
    /// The `/` menu, while it is shown.
    package var slash: Slash? { textView.slash }

    /// Opens the command palette at the caret, as Plain does on ⌘K.
    public func showCommands() {
        textView.showCommands(nil)
    }

    /// The palette's first row, Agent, when the host gives one: asked each time the palette opens,
    /// so it names the agent that wrote the file last. None: no Agent section.
    public var agentCommand: (() -> AgentCommand?)? {
        get { textView.agentCommand }
        set { textView.agentCommand = newValue }
    }

    /// The host's own rows of the palette, after the Agent row: asked each time it opens.
    public var hostCommands: (() -> [HostCommand])? {
        get { textView.hostCommands }
        set { textView.hostCommands = newValue }
    }
}

#endif
