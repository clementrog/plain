#if os(macOS)
import AppKit

/// What a send to an agent carried, marked in the margin while the agent is on it: a thin bar beside
/// each passage the user changed or noted, in a pale tint of the agent's colour, a soft light running down
/// it every 2.4 s. The passages are ranges kept here and moved along with each edit, never attributes
/// of the text. Where a line also has a bar of the agent's own changes (`ChangeMarks`), that bar is
/// the one drawn: it can be clicked.
///
/// Made at the click, with the text as sent: the passages are worked out off the main thread from that
/// text, and the edits typed meanwhile are replayed on them. Shown once the send went.
package final class SentMarks {
    private weak var view: EditorTextView?
    /// The passages, in the text as it is now. A zero-length range marks where lines were only removed:
    /// its line gets the bar.
    package private(set) var ranges: [NSRange] = []
    /// The passages are known: until then the edits are kept, to be replayed on them.
    package private(set) var known = false
    private var edits: [(edited: NSRange, delta: Int)] = []
    package private(set) var shown = false
    private var tint = NSColor.orange
    private var observer: NSObjectProtocol?
    private var timer: Timer?
    private var began = CACurrentMediaTime()

    package static let period: CFTimeInterval = 2.4
    private static var still: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    package init(view: EditorTextView) {
        self.view = view
        guard let storage = view.textStorage else { return }
        observer = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification, object: storage,
                                                          queue: nil) { [weak self, weak storage] _ in
            guard let self, let storage, storage.editedMask.contains(.editedCharacters) else { return }
            self.edited(storage.editedRange, delta: storage.changeInLength)
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        timer?.invalidate()
    }

    /// The passages in the text as sent: the edits typed since are replayed on them.
    package func setRanges(_ sent: [NSRange]) {
        ranges = sent
        for edit in edits { ranges = ranges.map { Self.moved($0, edited: edit.edited, delta: edit.delta) } }
        edits = []
        known = true
        refresh()
    }

    /// The send went: the bars show, in the agent's colour.
    package func show(tint: NSColor) {
        self.tint = tint
        shown = true
        began = CACurrentMediaTime()
        refresh()
    }

    /// Gone: the bars are cleared from the view.
    package func remove() {
        invalidateBars()
        shown = false
        timer?.invalidate()
        timer = nil
        if view?.sentMarks === self { view?.sentMarks = nil }
    }

    private func edited(_ edited: NSRange, delta: Int) {
        guard known else { return edits.append((edited, delta)) }
        ranges = ranges.map { Self.moved($0, edited: edited, delta: delta) }
        // Redraw both the old and new bar positions without asking for layout during the edit.
        if shown, !ranges.isEmpty, let view { view.setNeedsDisplay(view.visibleRect) }
    }

    /// A passage after an edit. Text typed at its very start goes before it, so it moves; typed at its
    /// end goes after it. An edit that overlaps it widens it to cover what was typed.
    package static func moved(_ range: NSRange, edited: NSRange, delta: Int) -> NSRange {
        let oldEnd = NSMaxRange(edited) - delta
        let start = range.location, end = NSMaxRange(range)
        if start >= oldEnd { return NSRange(location: start + delta, length: range.length) }
        if end <= edited.location { return range }
        let newStart = min(start, edited.location)
        let newEnd = max(end + delta, NSMaxRange(edited))
        return NSRange(location: newStart, length: max(0, newEnd - newStart))
    }

    // MARK: Drawing

    /// The bars, one per run of whole lines, in the view's coordinates; lines that have a bar of the
    /// agent's own changes are left out.
    package func bars() -> [NSRect] {
        guard shown, known, let view, let layout = view.layoutManager, let storage = view.textStorage,
              let x = ChangeMarks.barX(in: view) else { return [] }
        let runs = Self.runs(of: ranges, in: storage.string as NSString, excluding: view.changeMarks?.blocks.map(\.lines) ?? [])
        return runs.compactMap { run in
            let glyphs = layout.glyphRange(forCharacterRange: run, actualCharacterRange: nil)
            guard glyphs.length > 0 else { return nil }
            let top = layout.lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil).minY
            let bottom = layout.lineFragmentUsedRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil).maxY
            return NSRect(x: x, y: top + view.textContainerOrigin.y + 1, width: 3, height: bottom - top - 2)
        }
    }

    /// The runs of whole lines the bars stand beside: each line a passage touches, less the lines that
    /// have a bar of the agent's own changes (`theirs`, its blocks' lines), joined where they touch.
    package static func runs(of ranges: [NSRange], in text: NSString, excluding theirs: [NSRange]) -> [NSRange] {
        var lines: [NSRange] = []
        for range in ranges where range.location <= text.length {
            let whole = text.lineRange(for: NSRange(location: range.location, length: min(range.length, text.length - range.location)))
            var at = whole.location
            repeat {
                let line = text.lineRange(for: NSRange(location: at, length: 0))
                guard line.length > 0 else { break }
                lines.append(line)
                at = NSMaxRange(line)
            } while at < NSMaxRange(whole)
        }
        let kept = lines.filter { line in
            !theirs.contains { NSIntersectionRange($0, line).length > 0 || ($0.length == 0 && NSLocationInRange($0.location, line)) }
        }
        var runs: [NSRange] = []
        for line in kept.sorted(by: { $0.location < $1.location }) {
            if let last = runs.last, line.location <= NSMaxRange(last) {
                runs[runs.count - 1] = NSUnionRange(last, line)
            } else {
                runs.append(line)
            }
        }
        return runs
    }

    /// Over the text, for a part of the view being drawn.
    func drawMargin(in dirtyRect: NSRect) {
        let bars = bars().filter { $0.intersects(dirtyRect) }
        guard !bars.isEmpty, let view else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        // The text view clips its drawing to the text; the bars are left of it.
        NSGraphicsContext.current?.cgContext.resetClip()
        NSBezierPath(rect: dirtyRect.intersection(view.bounds)).setClip()
        let now = CACurrentMediaTime()
        for (index, bar) in bars.enumerated() {
            let shape = NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5)
            tint.withAlphaComponent(0.28).setFill()
            shape.fill()
            guard !Self.still else { continue }
            // The light: a soft segment running down, each bar a little after the one above.
            let t = (now - began) / Self.period - Double(index) * 0.2
            guard t >= 0 else { continue }
            let phase = t - t.rounded(.down)
            let eased = CGFloat(phase < 0.5 ? 2 * phase * phase : 1 - pow(-2 * phase + 2, 2) / 2)
            let length = max(14, bar.height * 0.5)
            let y = bar.minY - length + eased * (bar.height + length)
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            NSGradient(colors: [tint.withAlphaComponent(0), tint, tint.withAlphaComponent(0)])?
                .draw(in: NSRect(x: bar.minX, y: y, width: bar.width, height: length), angle: 90)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    /// While shown, the bars in view are drawn again 30 times a second for the light: only their rects.
    private func refresh() {
        invalidateBars()
        let moving = shown && known && !ranges.isEmpty && !Self.still
        if moving, timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.invalidateBars() }
        } else if !moving {
            timer?.invalidate()
            timer = nil
        }
    }

    private func invalidateBars() {
        guard let view else { return }
        let visible = view.visibleRect
        for bar in bars() where bar.intersects(visible) { view.setNeedsDisplay(bar.insetBy(dx: -1, dy: -1)) }
    }
}

#endif
