#if os(macOS)
import AppKit

extension Notes {
    @MainActor private static var marginDefaults: UserDefaults?
    @MainActor package private(set) static var marginShown = false {
        didSet {
            guard marginShown != oldValue else { return }
            TextContent.forEachLive { $0.view?.notesMarginChanged() }
            onMarginChange?()
        }
    }
    /// Told when the margin is shown or hidden, for Plain's Settings.
    @MainActor package static var onMarginChange: (() -> Void)?

    @MainActor package static func restoreMargin(from defaults: UserDefaults?) {
        marginDefaults = defaults
        marginShown = defaults?.bool(forKey: "PlainShowNotesInMargin") ?? false
    }

    @MainActor package static func toggleMargin() {
        marginShown.toggle()
        marginDefaults?.set(marginShown, forKey: "PlainShowNotesInMargin")
    }
}

extension EditorTextView {
    @objc package func toggleNotesMargin(_ sender: Any?) { Notes.toggleMargin() }

    func notesMarginChanged() {
        (textContainer as? ColumnContainer)?.showsNotesMargin = Notes.marginShown
        noteMarks.dismiss()
        noteMarks.resetHover()
        noteMarks.margin.reset()
        guard let storage = textStorage else { return }
        layoutManager?.invalidateLayout(forCharacterRange: NSRange(location: 0, length: storage.length), actualCharacterRange: nil)
        content?.alignTables()
        setNeedsDisplay(visibleRect)
        if noteMarks.hasMargin { noteMarks.margin.scheduleLayout() }
    }
}

/// The note's display text, with the same line metrics in the card and the margin. TextKit
/// truncates the second line at a glyph boundary and supplies the ellipsis.
final class NoteText: NSView {
    private let storage: NSTextStorage
    private let layout = NSLayoutManager()
    private let container: NSTextContainer
    let fullHeight: CGFloat
    let textWidth: CGFloat
    override var isFlipped: Bool { true }

    init(_ text: String, width: CGFloat) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: Theme.label,
            .paragraphStyle: Notes.paragraph(height: 18),
        ]
        storage = NSTextStorage(string: text, attributes: attributes)
        container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container)
        fullHeight = max(18, ceil(used.height / 18) * 18)
        textWidth = min(width, ceil(used.width))
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityValue(text)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    var isTruncated: Bool {
        guard container.maximumNumberOfLines != 0 else { return false }
        let glyphs = layout.glyphRange(for: container)
        return glyphs.length > 0 && (NSMaxRange(glyphs) < layout.numberOfGlyphs
            || layout.truncatedGlyphRange(inLineFragmentForGlyphAt: NSMaxRange(glyphs) - 1).location != NSNotFound)
    }

    func showFullText(_ full: Bool) {
        let lines = full ? 0 : 2
        guard container.maximumNumberOfLines != lines else { return }
        container.maximumNumberOfLines = lines
        container.lineBreakMode = full ? .byWordWrapping : .byTruncatingTail
        needsDisplay = true
    }

    func color(_ ink: NSColor) {
        storage.addAttribute(.foregroundColor, value: ink, range: NSRange(location: 0, length: storage.length))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        layout.drawGlyphs(forGlyphRange: layout.glyphRange(for: container), at: .zero)
    }
}

/// Rows use document coordinates, so they scroll with the lines they annotate. The editor routes
/// pointer events for both the marks and the read-only rows to the same hover state.
package final class NoteMargin {
    static let width: CGFloat = 280
    static let gap: CGFloat = 70
    private weak var marks: NoteMarks?
    private var rows: [Int: Row] = [:]
    private var hovered: Int?
    private var editing: Int?
    private var queued = false
    private var clickMonitor: Any?
    private var ordinaryMinHeight: CGFloat?

    init(marks: NoteMarks) { self.marks = marks }

    package private(set) var field: Notes.Field?
    package var frames: [NSRect] { rows.values.filter { $0.superview != nil }.map(\.frame).sorted { $0.minY < $1.minY } }
    package func isTruncated(_ note: NoteShape) -> Bool { rows[note.range.location]?.text.isTruncated == true }
    package func isActive(_ start: Int) -> Bool { editing.map { $0 == start } ?? (hovered == start) }

    func drawsMark(_ start: Int, at y: CGFloat) -> Bool {
        guard let mark = rows[start]?.mark else { return false }
        return mark.superview != nil && abs(mark.frame.minY - y) < 1
    }

    func note(at point: NSPoint) -> NoteShape? {
        guard let view = marks?.view, let left = (view.textContainer as? ColumnContainer)?.notesLeft else { return nil }
        let x = left + view.textContainerOrigin.x
        guard point.x >= x, point.x < x + Self.width else { return nil }
        return rows.values.first { row in
            row.superview != nil && row.frame.contains(point)
        }?.note
    }

    func hover(_ start: Int?) {
        guard hovered != start, editing == nil else { return }
        let old = hovered
        hovered = start
        let duration = start == nil ? 0.2 : 0.12
        layout(duration: duration, leaving: start == nil ? nil : old)
        marks?.redraw(old)
        marks?.redraw(start)
    }

    func scheduleLayout() {
        guard !queued else { return }
        queued = true
        DispatchQueue.main.async { [weak self] in
            self?.queued = false
            self?.layout()
        }
    }

    func edit(_ note: NoteShape, with field: Notes.Field) {
        guard let view = marks?.view, let window = view.window else { return }
        if rows[note.range.location]?.note != note { layout() }
        guard let row = rows[note.range.location] else { return }
        if row.superview == nil { view.scrollToVisible(row.frame) }
        let start = note.range.location
        editing = start
        self.field = field
        field.onClose = { [weak self] in self?.closeEditor() }
        field.onResize = { [weak self] in self?.layout(duration: 0.18) }
        field.view.frame = row.frame
        view.addSubview(field.view, positioned: .above, relativeTo: nil)
        layout(duration: 0.18)
        field.focus()
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self, weak window] event in
            guard let self, let field = self.field, let window else { return event }
            if event.window === window {
                if field.view.bounds.contains(field.view.convert(event.locationInWindow, from: nil)) { return event }
                // Identify the clicked note before keeping the old draft can move it.
                if event.type == .leftMouseDown, let marks = self.marks, let view = marks.view {
                    let point = view.convert(event.locationInWindow, from: nil)
                    if self.note(at: point) != nil || marks.visibleMarks().contains(where: { $0.mark.contains(point) }) {
                        return event
                    }
                }
            }
            self.closeEditor()
            return event
        }
    }

    func closeEditor(relayout: Bool = true) {
        guard let field else { return }
        self.field = nil
        editing = nil
        hovered = nil
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
            self.clickMonitor = nil
        }
        field.finish()
        if let view = marks?.view, view.window?.firstResponder === field.input { view.window?.makeFirstResponder(view) }
        field.view.removeFromSuperview()
        if relayout { layout(duration: 0.18) }
    }

    func reset() {
        closeEditor(relayout: false)
        clear()
    }

    private func clear() {
        for row in rows.values {
            row.removeFromSuperview()
            row.mark.removeFromSuperview()
        }
        rows.removeAll()
        hovered = nil
        if let minHeight = ordinaryMinHeight, let view = marks?.view {
            view.minSize.height = minHeight
            ordinaryMinHeight = nil
            view.sizeToFit()
        }
    }

    private func layout(duration: TimeInterval = 0, leaving: Int? = nil) {
        guard let marks, let view = marks.view else { return }
        guard marks.hasMargin, let left = (view.textContainer as? ColumnContainer)?.notesLeft else {
            closeEditor(relayout: false)
            if !rows.isEmpty { marks.resetHover() }
            clear()
            return
        }
        // Disk writes must not finish the draft and take the keys back to the document. Follow
        // an unchanged note; if its identity is lost, leave the draft at its last position.
        if let field { editing = field.currentNote?()?.range.location }
        let anchors = marks.marginAnchors(includingPageEnd: ordinaryMinHeight != nil)
        let visible = view.visibleRect
        let x = left + view.textContainerOrigin.x
        var next = -CGFloat.infinity
        var used = Set<Int>()
        var marksMoved = false
        // A shorter or longer row changes the available room for every row after it.
        Notes.animate(duration) { animated in
            for (note, y, mark) in anchors {
                let start = note.range.location
                let existing = rows[start]
                let row: Row
                if let existing, existing.note == note {
                    row = existing
                } else {
                    existing?.removeFromSuperview()
                    existing?.mark.removeFromSuperview()
                    row = Row(note)
                    rows[start] = row
                }
                used.insert(start)
                let active = isActive(start)
                let top = max(y, next)
                let rowHeight = row.height(full: active)
                let frame = NSRect(x: x, y: top, width: Self.width,
                                   height: editing == start ? field?.editorSize.height ?? rowHeight : rowHeight)
                next = frame.maxY + 8
                if editing == start, let field {
                    if field.view.frame != frame { (animated ? field.view.animator() : field.view).frame = frame }
                }
                let onPage = frame.intersects(visible)
                if onPage {
                    if row.superview == nil {
                        row.frame = frame
                        view.addSubview(row, positioned: .below, relativeTo: field?.view)
                    } else if row.frame != frame {
                        (animated ? row.animator() : row).frame = frame
                    }
                    row.isHidden = editing == start
                    if start != leaving { row.update(full: active, animated: animated) }
                } else {
                    row.removeFromSuperview()
                    row.frame = frame
                }
                if let mark, mark.intersects(visible) {
                    if row.mark.superview == nil {
                        row.mark.alphaValue = active ? 1 : 0.55
                        view.addSubview(row.mark, positioned: .below, relativeTo: field?.view)
                        marksMoved = true
                    }
                    if row.mark.frame != mark {
                        row.mark.frame = mark
                        marksMoved = true
                    }
                    let opacity: CGFloat = active ? 1 : 0.55
                    if start != leaving, row.mark.alphaValue != opacity {
                        (animated ? row.mark.animator() : row.mark).alphaValue = opacity
                    }
                } else if row.mark.superview != nil {
                    row.mark.removeFromSuperview()
                    marksMoved = true
                }
            }
        }
        if let leaving, let row = rows[leaving] {
            Notes.animate(0.2) { animated in
                row.update(full: false, animated: animated)
                (animated ? row.mark.animator() : row.mark).alphaValue = 0.55
            }
        }
        for start in Array(rows.keys) where !used.contains(start) {
            guard let row = rows.removeValue(forKey: start) else { continue }
            row.removeFromSuperview()
            if row.mark.superview != nil { marksMoved = true }
            row.mark.removeFromSuperview()
        }
        if marksMoved { view.setNeedsDisplay(visible) }
        // A stack at the end of a page may be taller than the text. Leave room to scroll to its end.
        let bottom = next + Theme.textInset.height
        if bottom > view.bounds.maxY, bottom.isFinite {
            if ordinaryMinHeight == nil { ordinaryMinHeight = view.minSize.height }
            view.minSize.height = bottom
            view.setFrameSize(NSSize(width: view.frame.width, height: bottom))
        } else if let minHeight = ordinaryMinHeight, bottom < view.minSize.height {
            view.minSize.height = minHeight
            ordinaryMinHeight = nil
            view.sizeToFit()
            if bottom > view.bounds.maxY, bottom.isFinite {
                ordinaryMinHeight = minHeight
                view.minSize.height = bottom
                view.setFrameSize(NSSize(width: view.frame.width, height: bottom))
            }
        }
    }

    private final class Row: NSView {
        let note: NoteShape
        let mark = Mark()
        let text: NoteText
        private let fill = NSView()
        private var full = false
        override var isFlipped: Bool { true }

        init(_ note: NoteShape) {
            self.note = note
            text = NoteText(note.said.isEmpty ? "An empty note" : note.said, width: NoteMargin.width - 20)
            super.init(frame: .zero)
            wantsLayer = true
            clipsToBounds = true
            fill.wantsLayer = true
            fill.layer?.cornerRadius = 8
            fill.alphaValue = 0
            fill.autoresizingMask = [.width, .height]
            addSubview(fill)
            text.frame = NSRect(x: 10, y: 8, width: NoteMargin.width - 20, height: text.fullHeight)
            addSubview(text)
            paint()
        }

        required init?(coder: NSCoder) { fatalError("not used") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func height(full: Bool) -> CGFloat { 16 + (full ? text.fullHeight : min(36, text.fullHeight)) }

        func update(full: Bool, animated: Bool) {
            guard self.full != full else { return }
            self.full = full
            text.showFullText(full)
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            (animated ? fill.animator() : fill).alphaValue = full ? 1 : 0
            (animated ? text.animator() : text).alphaValue = full ? 1 : (dark ? 0.45 : 0.50)
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            paint()
        }

        private func paint() {
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let side = Theme.side(for: effectiveAppearance)
            fill.layer?.backgroundColor = (side.map { NSColor($0.code) } ?? (dark ? NSColor.white.withAlphaComponent(0.06)
                : NSColor(srgbRed: 245/255, green: 245/255, blue: 247/255, alpha: 1))).cgColor
            text.color(side.map { NSColor($0.text) } ?? (dark ? NSColor(srgbRed: 199/255, green: 199/255, blue: 204/255, alpha: 1)
                : NSColor(srgbRed: 58/255, green: 58/255, blue: 60/255, alpha: 1)))
            text.showFullText(full)
            text.alphaValue = full ? 1 : (dark ? 0.45 : 0.50)
            mark.needsDisplay = true
        }

        override func resizeSubviews(withOldSize oldSize: NSSize) {
            fill.frame = bounds
        }
    }

    private final class Mark: NSView {
        override var isFlipped: Bool { true }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            setAccessibilityElement(false)
        }

        required init?(coder: NSCoder) { fatalError("not used") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func draw(_ dirtyRect: NSRect) {
            Notes.drawMark(over: bounds, lineTop: bounds.minY, lit: true, opacity: 1)
        }
    }
}

#endif
