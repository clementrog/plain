import Foundation
#if os(macOS)
import AppKit
#endif

/// A table of contents in the text, and the contents card over it.
///
/// `/toc` (or Table of Contents in ⌘K) writes a line `<!-- toc h2-h3 -->`, not drawn off the caret's
/// line, and under it a list of links to the headings at those levels, `- [Title](#title)`, nested
/// by level. The marker lets Plain update an out-of-date list after a user edit, once the caret
/// leaves the heading. The update is an undo step of its own.
/// Never after a write from disk, an undo or a redo, and never in YAML.
///
/// The anchors are GitHub's, so the links work there too; a ⌘-click on one jumps to its heading.
///
/// The card (View > Show Contents, ⌃⌘S, off at first) floats at the top right of the text and
/// lists the headings; the section in view is marked, and a click goes to a heading.
package enum Contents {
    // MARK: Levels

    /// The levels a spec names, in order, each once: `h2`, `h1,h3`, `h1-h4`, `1-3`, `H2–H3`. What
    /// is still being typed counts as far as it goes: `h1-` is H1, `h1,` too. Nil when it names none.
    package static func levels(_ spec: String) -> [Int]? {
        let folded = spec.lowercased().replacingOccurrences(of: "\u{2013}", with: "-").replacingOccurrences(of: " ", with: "")
        guard !folded.isEmpty else { return nil }
        var found = Set<Int>()
        for part in folded.split(separator: ",", omittingEmptySubsequences: true) {
            let ends = part.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            guard ends.count <= 2 else { return nil }
            func level(_ end: String) -> Int? {
                let digits = end.hasPrefix("h") ? String(end.dropFirst()) : end
                guard digits.count == 1, let value = Int(digits), (1...6).contains(value) else { return nil }
                return value
            }
            guard let low = level(ends[0]) else { return nil }
            if ends.count == 2, !ends[1].isEmpty {
                guard let high = level(ends[1]), high >= low else { return nil }
                found.formUnion(low...high)
            } else {
                found.insert(low)
            }
        }
        return found.isEmpty ? nil : found.sorted()
    }

    /// How the marker line writes levels: `h2-h3` for a run, `h1` alone, `h1,h3` otherwise.
    package static func spec(_ levels: [Int]) -> String {
        guard let first = levels.first, let last = levels.last else { return "" }
        if levels.count > 1, levels == Array(first...last) { return "h\(first)-h\(last)" }
        return levels.map { "h\($0)" }.joined(separator: ",")
    }

    /// How the lists show them, on the right of the row: `H2–H3`, `H1`, `H1, H3`.
    package static func label(_ levels: [Int]) -> String {
        guard let first = levels.first, let last = levels.last else { return "" }
        if levels.count > 1, levels == Array(first...last) { return "H\(first)\u{2013}H\(last)" }
        return levels.map { "H\($0)" }.joined(separator: ", ")
    }

    /// The headings without the document's title: a lone level 1 heading that comes first.
    package static func withoutTitle(_ headings: [HeadingShape]) -> [HeadingShape] {
        guard headings.first?.level == 1, headings.filter({ $0.level == 1 }).count == 1 else { return headings }
        return Array(headings.dropFirst())
    }

    /// The levels when none are typed: the two top levels under the title. A file with one H1
    /// first and H2s under it lists H2 and H3; a file with several H1s lists H1 and H2.
    package static func defaultLevels(_ headings: [HeadingShape]) -> [Int] {
        guard let top = withoutTitle(headings).map(\.level).min() else { return headings.isEmpty ? [2, 3] : [1] }
        return Array(top...min(top + 1, 6))
    }

    /// What is typed after `/` or in ⌘K, split: the words, and the levels after them when the last
    /// word names some (`toc h1-h4`). Without levels, the whole query.
    package static func splitLevels(_ query: String) -> (words: String, levels: [Int]?) {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard let space = trimmed.lastIndex(of: " ") else { return (query, nil) }
        let last = String(trimmed[trimmed.index(after: space)...])
        guard let levels = levels(last) else { return (query, nil) }
        return (String(trimmed[..<space]), levels)
    }

    // MARK: Anchors

    /// GitHub's anchor for a heading: lower case, letters, digits, `_` and `-` kept, every other
    /// sign dropped, each space a `-`.
    package static func slug(_ title: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in title.lowercased().unicodeScalars {
            if scalar == " " {
                out.append("-")
            } else if scalar == "-" || scalar == "_" || CharacterSet.letters.contains(scalar)
                        || CharacterSet.decimalDigits.contains(scalar) || CharacterSet.nonBaseCharacters.contains(scalar) {
                out.append(scalar)
            }
        }
        return String(out)
    }

    /// The anchor of each heading, in order: a second heading with the same anchor gets `-1`, a
    /// third `-2`, as on GitHub (github-slugger: a name already taken counts up from its own).
    package static func anchors(_ headings: [HeadingShape]) -> [String] {
        var occurrences: [String: Int] = [:]
        return headings.map { heading in
            let base = slug(heading.title)
            var result = base
            while occurrences[result] != nil {
                occurrences[base, default: 0] += 1
                result = "\(base)-\(occurrences[base]!)"
            }
            occurrences[result] = 0
            return result
        }
    }

    /// The heading an in-page link names, `#part-two`, if any. Percent escapes and case do not count.
    package static func heading(for link: String, in headings: [HeadingShape]) -> HeadingShape? {
        guard link.hasPrefix("#"), link.count > 1 else { return nil }
        let wanted = (String(link.dropFirst()).removingPercentEncoding ?? String(link.dropFirst())).lowercased()
        let names = anchors(headings)
        return names.firstIndex(of: wanted).map { headings[$0] }
    }

    // MARK: The list

    /// The list's lines for these headings at these levels, without a line ending: `- [Title](#title)`,
    /// two spaces more for each level down, never more than one step deeper than the line above.
    package static func lines(_ headings: [HeadingShape], levels: [Int]) -> [String] {
        let names = anchors(headings)
        var out: [String] = []
        var previous = -1
        for (heading, name) in zip(headings, names) {
            guard let depth = levels.firstIndex(of: heading.level) else { continue }
            let indent = min(depth, previous + 1)
            previous = indent
            let title = linkText(heading.title)
            out.append(String(repeating: "  ", count: indent) + "- [\(title)](#\(name))")
        }
        return out
    }

    /// A heading's text as the text of a link: a `[` or `]` gets a backslash, so the link holds.
    /// An escape the heading has, `\*`, stays as it is, so the link shows what the heading shows.
    static func linkText(_ title: String) -> String {
        var out = ""
        var characters = title.makeIterator()
        while let character = characters.next() {
            if character == "\\" {
                guard let next = characters.next() else { out += "\\\\"; break }
                // Before anything but ASCII punctuation a backslash is only text: it is doubled.
                out += (next.isASCII && (next.isPunctuation || next.isSymbol) ? "\\" : "\\\\") + String(next)
            } else {
                out += character == "[" || character == "]" ? "\\" + String(character) : String(character)
            }
        }
        return out
    }

    /// The marker line and the list, each line after `prefix` (the indent and `>` of a quote),
    /// joined by `newline`, with no line ending at the end. Nil when no heading is at those levels.
    package static func block(_ headings: [HeadingShape], levels: [Int], prefix: String, newline: String) -> String? {
        let items = lines(headings, levels: levels)
        guard !items.isEmpty else { return nil }
        return ([prefix + "<!-- toc \(spec(levels)) -->"] + items.map { prefix + $0 }).joined(separator: newline)
    }

    /// A table of contents found in the text: its marker line, the list under it (from the start of
    /// its first line to the end of its last, empty when there is none), its levels and its prefix.
    package struct Found: Equatable {
        package var marker: NSRange
        package var list: NSRange
        package var levels: [Int]
        package var prefix: String
    }

    private static let markerLine = try! NSRegularExpression(
        pattern: #"^([ \t>]*)<!--[ \t]*toc(?:[ \t]+([^>]*?))?[ \t]*-->[ \t]*$"#, options: [.caseInsensitive])
    private static let item = try! NSRegularExpression(pattern: #"^[ \t]*[-*+][ \t]"#)

    /// Whether this line, without its line ending, is the marker of a table of contents: the line
    /// `find` reads as one, its levels readable. Off the revealed line it is not drawn.
    package static func isMarker(_ line: String) -> Bool {
        let text = line as NSString
        guard let match = markerLine.firstMatch(in: line, range: NSRange(location: 0, length: text.length)) else { return false }
        let spec = match.range(at: 2).location == NSNotFound ? "" : text.substring(with: match.range(at: 2))
        return spec.isEmpty || levels(spec) != nil
    }

    /// Every table of contents in the text, in order. `skip` says a character is in code or front
    /// matter, where a marker is only text.
    package static func find(in text: NSString, skip: (Int) -> Bool = { _ in false }) -> [Found] {
        var found: [Found] = []
        var position = 0
        let length = text.length
        while position < length {
            let line = TableEdit.lineContents(at: position, in: text)
            let next = NSMaxRange(text.lineRange(for: NSRange(location: position, length: 0)))
            let from = position
            position = next > from ? next : length
            guard line.length >= 11, text.range(of: "toc", options: [.caseInsensitive], range: line).location != NSNotFound,
                  let match = markerLine.firstMatch(in: text as String, range: line), !skip(line.location)
            else { continue }
            let prefix = text.substring(with: match.range(at: 1))
            let spec = match.range(at: 2).location == NSNotFound ? "" : text.substring(with: match.range(at: 2))
            // A marker whose levels cannot be read is not Plain's: it is left alone.
            guard let levels = spec.isEmpty ? [] : self.levels(spec) else { continue }
            var listStart = NSMaxRange(text.lineRange(for: NSRange(location: line.location, length: 0)))
            var listEnd = listStart
            var at = listStart
            let start = listStart
            while at < length {
                let row = TableEdit.lineContents(at: at, in: text)
                let rowText = text.substring(with: row)
                guard rowText.hasPrefix(prefix) else { break }
                let rest = String(rowText.dropFirst(prefix.count))
                guard item.firstMatch(in: rest, range: NSRange(location: 0, length: (rest as NSString).length)) != nil else { break }
                listEnd = NSMaxRange(row)
                let after = NSMaxRange(text.lineRange(for: NSRange(location: at, length: 0)))
                if after <= at { break }
                at = after
            }
            if listEnd == start { listStart = start }
            found.append(Found(marker: line, list: NSRange(listStart..<listEnd), levels: levels, prefix: prefix))
            // On after the list: the line after its last.
            if listEnd > start { position = max(position, NSMaxRange(text.lineRange(for: NSRange(location: listEnd - 1, length: 0)))) }
        }
        return found
    }

    /// The edits that bring every table of contents in line with the headings, last first apart,
    /// in order: each replaces the list under a marker. None when all match.
    package static func refresh(_ text: NSString, headings: [HeadingShape], skip: (Int) -> Bool = { _ in false })
        -> [(range: NSRange, text: String)] {
        let newline = lineEnding(of: text)
        var edits: [(range: NSRange, text: String)] = []
        for toc in find(in: text, skip: skip) {
            let levels = toc.levels.isEmpty ? defaultLevels(headings) : toc.levels
            let wanted = lines(headings, levels: levels).map { toc.prefix + $0 }.joined(separator: newline)
            let now = text.substring(with: toc.list)
            guard wanted != now else { continue }
            if toc.list.length == 0 {
                // No list under the marker yet: it goes on the lines after it.
                guard !wanted.isEmpty else { continue }
                edits.append((NSRange(location: NSMaxRange(toc.marker), length: 0), newline + wanted))
            } else {
                edits.append((toc.list, wanted))
            }
        }
        return edits
    }

    /// The text's first line ending, or `\n`.
    static func lineEnding(of text: NSString) -> String {
        let newline = text.range(of: "\n")
        guard newline.location != NSNotFound else { return "\n" }
        return newline.location > 0 && text.character(at: newline.location - 1) == 13 ? "\r\n" : "\n"
    }

    // MARK: The card's rows

    /// What the card lists: the headings without the title, three levels from the top one.
    package static func cardRows(_ headings: [HeadingShape]) -> [HeadingShape] {
        let rows = withoutTitle(headings)
        guard let top = rows.map(\.level).min() else { return [] }
        return rows.filter { $0.level <= top + 2 }
    }

    /// The heading a section belongs to, for the go-to list: the nearest one above it with a lower
    /// level. Nil for a heading at the top.
    package static func parents(_ headings: [HeadingShape]) -> [String?] {
        let title = withoutTitle(headings).count != headings.count ? headings.first : nil
        var stack: [HeadingShape] = []
        return headings.map { heading in
            while let last = stack.last, last.level >= heading.level { stack.removeLast() }
            let parent = stack.last.flatMap { $0 == title ? nil : $0.title }
            stack.append(heading)
            return parent
        }
    }

    // MARK: The setting

    /// Whether the card is shown, for every view of the app. The host remembers it.
    @MainActor package static var cardShown = false {
        didSet {
            guard cardShown != oldValue else { return }
            NotificationCenter.default.post(name: cardChanged, object: nil)
        }
    }

    static let cardChanged = Notification.Name("PlainContentsCardChanged")
}

#if os(macOS)
// MARK: In the view

extension EditorTextView {
    /// Format > Table of Contents: the list at the caret's line, at the levels the headings call
    /// for. From the `/` menu and ⌘K, at the levels typed.
    @objc package func insertContents(_ sender: Any?) {
        insertContents(levels: nil, replacing: nil)
    }

    /// Writes the marker and the list on the caret's line, or in place of `typed` (the `/` and what
    /// follows it): in place of the line when nothing else is on it, list marker included, else on
    /// the lines under it, in the same quote or indent. The caret goes on a new line under it. One
    /// undo step. Beeps when no heading is at those levels.
    package func insertContents(levels typedLevels: [Int]?, replacing typed: NSRange?) {
        guard isEditable, !hasMarkedText(), let content, !content.isYAML else { return NSSound.beep() }
        let text = string as NSString
        let headings = content.styledHeadings()
        let levels = typedLevels ?? Contents.defaultLevels(headings)
        let anchor = typed?.location ?? selectedRange().location
        let line = TableEdit.lineContents(at: anchor, in: text)
        var container = line.location
        while container < NSMaxRange(line), TableEdit.isBlank(text.character(at: container)) || text.character(at: container) == 62 {
            container += 1
        }
        let prefix = text.substring(with: NSRange(line.location..<container))
        let newline = Contents.lineEnding(of: text)
        guard let block = Contents.block(headings, levels: levels, prefix: prefix, newline: newline) else { return NSSound.beep() }
        let end = typed.map(NSMaxRange) ?? NSMaxRange(line)
        let rest = text.substring(with: NSRange(end..<NSMaxRange(line)))
        let alone = rest.utf16.allSatisfy(TableEdit.isBlank)
            && (typed != nil ? true : text.substring(with: NSRange(container..<NSMaxRange(line))).utf16.allSatisfy(TableEdit.isBlank))
        func length(_ string: String) -> Int { (string as NSString).length }
        let change: FormatEdit.Change
        if alone {
            // The list marker before a `/toc` goes with it: the list is a block of its own.
            let made = block + newline + prefix
            change = FormatEdit.Change(range: NSRange(line.location..<NSMaxRange(line)), text: made,
                                       selection: NSRange(location: line.location + length(made), length: 0))
        } else if let typed {
            let made = rest + newline + block + newline + prefix
            change = FormatEdit.Change(range: NSRange(typed.location..<NSMaxRange(line)), text: made,
                                       selection: NSRange(location: typed.location + length(made), length: 0))
        } else {
            let made = newline + block + newline + prefix
            change = FormatEdit.Change(range: NSRange(location: NSMaxRange(line), length: 0), text: made,
                                       selection: NSRange(location: NSMaxRange(line) + length(made), length: 0))
        }
        contentsRefreshing = true
        apply(change)
        contentsRefreshing = false
    }

    /// After a user edit, once the caret is off every heading and out of the lists,
    /// each table of contents that no longer matches the headings is written again. Later on the
    /// main thread, never inside the edit or the selection change that asks for it.
    func followContents() {
        guard contentsPending, !contentsFollowScheduled else { return }
        contentsFollowScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.contentsFollowScheduled = false
            self.refreshContents()
        }
    }

    package func refreshContents() {
        guard contentsPending, isEditable, !hasMarkedText(), let content, !content.isYAML,
              let storage = textStorage else { return }
        let text = storage.string as NSString
        // Cheap first: no marker, nothing to keep.
        guard text.range(of: "<!--").location != NSNotFound else { return contentsPending = false }
        // A long text is styled off the main thread: the lists wait for it rather than parse here.
        guard content.isStyled || text.length <= TextContent.immediateLimit else {
            content.whenStyled.append { [weak self] in self?.followContents() }
            return
        }
        let headings = content.styledHeadings()
        let caret = selectedRange()
        let caretLine = text.lineRange(for: NSRange(location: min(caret.location, text.length), length: 0))
        // Still typing a heading: the list follows once the caret leaves its line.
        if headings.contains(where: { NSLocationInRange($0.lineStart, caretLine) }) { return }
        let styles = content.styles, body = content.body
        let skip: (Int) -> Bool = { index in
            index < body || (index < styles.count && styles[index] & (Style.code.rawValue | Style.codeBlock.rawValue) != 0)
        }
        let edits = Contents.refresh(text, headings: headings, skip: skip)
        // Editing a list by hand: it is written again once the caret leaves it.
        let tocs = Contents.find(in: text, skip: skip)
        if tocs.contains(where: { NSLocationInRange(caret.location, NSRange($0.marker.location..<max(NSMaxRange($0.list), NSMaxRange($0.marker) + 1))) }),
           !edits.isEmpty { return }
        contentsPending = false
        guard !edits.isEmpty else { return }
        let top = topCharacter()
        breakUndoCoalescing()
        contentsRefreshing = true
        defer { contentsRefreshing = false }
        // One call for all of them: asked one by one, the undo of the later ranges lands at the wrong places.
        guard shouldChangeText(inRanges: edits.map { NSValue(range: $0.range) }, replacementStrings: edits.map(\.text)) else { return }
        storage.beginEditing()
        for edit in edits.reversed() { storage.replaceCharacters(in: edit.range, with: edit.text) }
        storage.endEditing()
        didChangeText()
        undoManager?.setActionName("Update Table of Contents")
        breakUndoCoalescing()
        func moved(_ position: Int) -> Int {
            var shift = 0
            for edit in edits where NSMaxRange(edit.range) <= position { shift += (edit.text as NSString).length - edit.range.length }
            return position + shift
        }
        if storage.length <= TextContent.immediateLimit { content.restyleNow() }
        setSelectedRanges(selectedRanges.map { NSValue(range: NSRange(location: moved($0.rangeValue.location), length: $0.rangeValue.length)) },
                          affinity: .downstream, stillSelecting: false)
        if let top { restoreTop(character: moved(top.character), offset: top.offset) }
    }

    /// The character at the top of the window and how far its line is above the window's top.
    private func topCharacter() -> (character: Int, offset: CGFloat)? {
        guard let layoutManager, let textContainer, (textStorage?.length ?? 0) > 0 else { return nil }
        let top = visibleRect.minY - textContainerOrigin.y
        let glyph = layoutManager.glyphIndex(for: NSPoint(x: 0, y: max(top, 0)), in: textContainer)
        let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        return (layoutManager.characterIndexForGlyph(at: glyph), top - line.minY)
    }

    private func restoreTop(character: Int, offset: CGFloat) {
        guard let layoutManager, let scroll = enclosingScrollView, let length = textStorage?.length, length > 0 else { return }
        let index = min(character, length - 1)
        layoutManager.ensureLayout(forCharacterRange: NSRange(location: 0, length: index + 1))
        let glyph = layoutManager.glyphIndexForCharacter(at: index)
        let lineTop = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
        let clip = scroll.contentView
        let y = convert(NSPoint(x: 0, y: lineTop + offset + textContainerOrigin.y), to: clip).y
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: clip.bounds.minX, y: y), size: clip.bounds.size)).origin)
        scroll.reflectScrolledClipView(clip)
    }

    /// A link to a heading of this text, `#part-two`: it goes there, as a pick in the go-to list
    /// does. True when the link is one, found or not; a heading it does not find beeps.
    package func openInPageLink(_ destination: String) -> Bool {
        guard destination.hasPrefix("#"), let content, !content.isYAML else { return false }
        if let heading = Contents.heading(for: destination, in: content.styledHeadings()) {
            goToLine(at: heading.lineStart, animated: true)
        } else {
            NSSound.beep()
        }
        return true
    }

    /// View > Show Contents (⌃⌘S): the card on or off, for every tab.
    @objc package func toggleContents(_ sender: Any?) { PlainEditorView.toggleContents() }

    /// Refresh the card when the headings may have changed. The tables of contents follow a
    /// level or title change made by the user.
    func headingsChanged() {
        (enclosingScrollView as? PlainEditorView)?.contentsCard?.reload()
        guard let content, !content.isYAML else { return }
        let signature = content.styledHeadingsIfStyled().map { "\($0.level) \($0.title)" }
        guard signature != contentsSignature else { return }
        contentsSignature = signature
        if contentsLastEditOwn {
            contentsPending = true
            followContents()
        }
    }
}

extension PlainEditorView {
    /// Whether the contents card shows, in every view of the app, as View > Show Contents in Plain.
    /// Off at first.
    public static var showsContents: Bool {
        get { Contents.cardShown }
        set { Contents.cardShown = newValue }
    }

    /// Told when Show Contents turns the card on or off, so the host can remember it.
    public static var onContentsShownChange: ((Bool) -> Void)?

    package static func toggleContents() {
        Contents.cardShown.toggle()
        onContentsShownChange?(Contents.cardShown)
    }
}

// MARK: The card

/// The contents card: at the top right of the text, over it, a rounded card with "Contents" and
/// the headings, three levels, the title left out. The section at the top of the window is
/// marked; a click goes to its heading in 80 ms.
@MainActor
package final class ContentsCard: NSView {
    private weak var editor: PlainEditorView?
    private let face = Commands.Box(radius: 12, fill: ContentsCard.back, border: Commands.Paint.border)
    private let scroll = NSScrollView()
    private let list = Rows()
    private let header = NSTextField(labelWithString: "Contents")
    private let keys = NSTextField(labelWithString: "\u{2303}\u{2318}S")
    package private(set) var rows: [HeadingShape] = []
    package private(set) var current: Int?

    package static let width: CGFloat = 200
    package static let rowHeight: CGFloat = 24
    package static let headerHeight: CGFloat = 28
    static let back = Commands.Paint.color(0xFFFFFFF0, 0x26272BF0) { $0.panel.at(0.94) }
    static let markFill = Commands.Paint.color(0x0000000F, 0xFFFFFF14) { $0.code }
    static let hoverFill = Commands.Paint.color(0x0000000A, 0xFFFFFF0D) { $0.hover }
    static let dim = Commands.Paint.color(0x6E6E73FF, 0xA1A1A6FF) { $0.muted }

    package var titles: [String] { rows.map(\.title) }
    package var currentTitle: String? { current.map { rows[$0].title } }

    init(editor: PlainEditorView) {
        self.editor = editor
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 100))
        wantsLayer = true
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.12
        layer?.shadowRadius = 12
        layer?.shadowOffset = NSSize(width: 0, height: -6)
        face.frame = bounds
        face.autoresizingMask = [.width, .height]
        addSubview(face)
        for label in [header, keys] {
            label.font = .systemFont(ofSize: 11, weight: label === header ? .semibold : .regular)
            label.textColor = Commands.Paint.secondary
            addSubview(label)
        }
        list.card = self
        scroll.documentView = list
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        // Near the window's top, a scroll view would make room for the title bar on its own.
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsetsZero
        // In the card, which is flipped: the face behind them is not.
        addSubview(scroll)
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
        setAccessibilityLabel("Contents")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    package override var isFlipped: Bool { true }

    /// The rows again from the headings, then the card's place and the section marked.
    func reload() {
        guard let editor else { return }
        let content = editor.content
        rows = content.isYAML ? [] : Contents.cardRows(content.styledHeadingsIfStyled())
        let top = rows.map(\.level).min() ?? 1
        list.indents = rows.map { CGFloat(min($0.level - top, 2)) * 12 }
        place()
        updateCurrent()
        list.needsDisplay = true
    }

    /// At the top right of the window's text, under its top inset; as tall as its rows, no more
    /// than 60% of the window, the rest scrolling inside it.
    func place() {
        guard let editor else { return }
        let shown = Contents.cardShown && !rows.isEmpty
        isHidden = !shown
        guard shown else { return }
        let inset = editor.contentInsets.top
        let room = max(editor.bounds.height - inset, 120)
        let content = CGFloat(rows.count) * Self.rowHeight
        let height = min(Self.headerHeight + content + 6, room * 0.6)
        let x = editor.bounds.maxX - Self.width - 16
        let y = editor.isFlipped ? inset + 12 : editor.bounds.maxY - inset - 12 - height
        frame = NSRect(x: x, y: y, width: Self.width, height: height)
        header.frame = NSRect(x: 14, y: 8, width: 120, height: 14)
        keys.sizeToFit()
        keys.frame = NSRect(x: Self.width - 14 - keys.frame.width, y: 8, width: keys.frame.width, height: 14)
        scroll.frame = NSRect(x: 6, y: Self.headerHeight, width: Self.width - 12, height: height - Self.headerHeight - 6)
        list.frame = NSRect(x: 0, y: 0, width: Self.width - 12, height: max(content, scroll.frame.height))
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: 12, cornerHeight: 12, transform: nil)
    }

    /// The section at the top of the window: the last heading that starts above a line a little
    /// under the window's top.
    func updateCurrent() {
        guard let editor, !isHidden, !rows.isEmpty else { return }
        let view = editor.textView
        guard let layout = view.layoutManager, let container = view.textContainer, (view.textStorage?.length ?? 0) > 0 else { return }
        let point = NSPoint(x: 0, y: view.visibleRect.minY - view.textContainerOrigin.y + 24)
        let glyph = layout.glyphIndex(for: point, in: container)
        let character = layout.characterIndexForGlyph(at: glyph)
        var mark = rows.lastIndex { $0.lineStart <= character }
        // At the very end, the last section, even if its heading is below the top.
        if view.visibleRect.maxY >= view.bounds.maxY - 1, !rows.isEmpty, let last = rows.indices.last,
           rows[last].lineStart >= character { mark = rows.lastIndex { $0.lineStart < view.characterIndexAtBottom() } ?? mark }
        guard mark != current else { return }
        current = mark
        list.needsDisplay = true
        if let mark { list.scrollToVisible(NSRect(x: 0, y: CGFloat(mark) * Self.rowHeight, width: 1, height: Self.rowHeight)) }
    }

    /// A click on a row: to its heading.
    func pick(_ row: Int) {
        guard let editor, rows.indices.contains(row) else { return }
        editor.textView.window?.makeFirstResponder(editor.textView)
        editor.textView.goToLine(at: rows[row].lineStart, animated: true)
    }

    /// The rows, drawn: the font of the text, 12 pt in a mono one, 13 in any other.
    final class Rows: NSView {
        weak var card: ContentsCard?
        var indents: [CGFloat] = []
        private var hovered: Int?
        private var tracking: NSTrackingArea?

        override var isFlipped: Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                      owner: self)
            addTrackingArea(area)
            tracking = area
        }

        private func row(at point: NSPoint) -> Int? {
            guard let card else { return nil }
            let row = Int(point.y / ContentsCard.rowHeight)
            return card.rows.indices.contains(row) ? row : nil
        }

        override func mouseMoved(with event: NSEvent) {
            let row = row(at: convert(event.locationInWindow, from: nil))
            guard row != hovered else { return }
            hovered = row
            needsDisplay = true
        }

        override func mouseExited(with event: NSEvent) {
            hovered = nil
            needsDisplay = true
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .arrow)
        }

        override func mouseDown(with event: NSEvent) {
            if let row = row(at: convert(event.locationInWindow, from: nil)) { card?.pick(row) }
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let card else { return }
            let font = Theme.font(size: 13, mono: 12)
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            effectiveAppearance.performAsCurrentDrawingAppearance {
                for (index, heading) in card.rows.enumerated() {
                    let rect = NSRect(x: 0, y: CGFloat(index) * ContentsCard.rowHeight, width: bounds.width, height: ContentsCard.rowHeight)
                    guard rect.intersects(dirtyRect) else { continue }
                    let marked = index == card.current
                    if marked || index == hovered {
                        (marked ? ContentsCard.markFill : ContentsCard.hoverFill).setFill()
                        NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
                    }
                    let color = marked || index == hovered ? Commands.Paint.text : ContentsCard.dim
                    let indent = card.list.indents.indices.contains(index) ? card.list.indents[index] : 0
                    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: style]
                    let height = font.ascender - font.descender + font.leading
                    let textRect = NSRect(x: rect.minX + 8 + indent, y: rect.minY + (rect.height - height) / 2,
                                          width: rect.width - 16 - indent, height: height)
                    (heading.title as NSString).draw(with: textRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                                     attributes: attributes)
                }
            }
        }
    }
}

extension EditorTextView {
    /// The character at the bottom of the window.
    func characterIndexAtBottom() -> Int {
        guard let layoutManager, let textContainer else { return 0 }
        let point = NSPoint(x: 0, y: visibleRect.maxY - textContainerOrigin.y - 1)
        return layoutManager.characterIndexForGlyph(at: layoutManager.glyphIndex(for: point, in: textContainer))
    }
}

#endif
