import AppKit
import PlainKit

/// The title of a tab, left of the title bar, on one line: the file's name, then the writer's logo
/// with "+4 −2", lines added and removed since the user last saw the file, as git counts them.
/// Then "2 conflicts" in amber while a write on disk left some open, or "Changed on disk, not merged" in
/// place of the counts when that state holds. The name alone with none of these: it never moves
/// when they come or go. A click on the counts opens the review panel (ReviewPanel.swift); one on
/// the conflicts goes to the next one.
final class ChangesTitle: NSView {
    static let height: CGFloat = 22

    var name = "" { didSet { if name != oldValue { refresh() } } }
    /// The room the title bar has for it: a long name is cut in the middle, so what follows it stays in view.
    var maxWidth: CGFloat = .greatestFiniteMagnitude { didSet { if maxWidth != oldValue { refresh() } } }
    private(set) var added = 0
    private(set) var removed = 0
    private(set) var changes = 0
    private(set) var conflicts = 0
    private(set) var notMerged = false
    /// "claude", "codex", or nil when Plain does not know who wrote the file.
    private(set) var writer: String?
    /// The review panel is open: the counts show pressed.
    var pressed = false { didSet { if pressed != oldValue { needsDisplay = true } } }
    /// The agent on this file now, after a send: "claude" or "codex". Its logo stays after the name,
    /// moving, with a pale light over the name (AgentWork.swift). The tabs show the same.
    private(set) var working: String?
    /// When the counts last came in, for their slide.
    private(set) var countsSince: CFTimeInterval?
    /// The counts slide in over this long, 6 pt from the right, fading in.
    static let slide: CFTimeInterval = 0.26
    /// Told on each frame of the slide, so the tabs draw it too.
    var onSlide: (() -> Void)?
    private var slideTimer: Timer?
    private let overlay = WorkingOverlay(frame: .zero)

    var onCounts: (() -> Void)?
    var onConflicts: (() -> Void)?

    override var isFlipped: Bool { true }

    /// The file's name: a label, so that Rename finds the title in the title bar, and a double-click
    /// on it renames the file, as on the system's own title.
    private let nameLabel: NSTextField = {
        let label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = Theme.own(.labelColor, Theme.label)
        label.lineBreakMode = .byTruncatingMiddle
        return label
    }()

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 200, height: Self.height))
        addSubview(nameLabel)
        addSubview(overlay)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(changes: Int, added: Int, removed: Int, conflicts: Int, notMerged: Bool, writer: String?, working: String? = nil) {
        guard (changes, added, removed, conflicts, notMerged, writer) != (self.changes, self.added, self.removed, self.conflicts, self.notMerged, self.writer)
                || working != self.working else { return }
        let hadCounts = showsCounts
        (self.changes, self.added, self.removed, self.conflicts, self.notMerged, self.writer, self.working) = (changes, added, removed, conflicts, notMerged, writer, working)
        if showsCounts, !hadCounts { startSlide() }
        refresh()
    }

    /// How far the counts are in, 0 to 1, eased.
    var countsIn: CGFloat {
        guard let since = countsSince else { return 1 }
        let t = min(1, max(0, (CACurrentMediaTime() - since) / Self.slide))
        return CGFloat(1 - pow(1 - t, 3))
    }

    private func startSlide() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, window != nil || onSlide != nil else { return }
        countsSince = CACurrentMediaTime()
        slideTimer?.invalidate()
        slideTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                if self.countsIn >= 1 { self.countsSince = nil; timer.invalidate() }
                self.needsDisplay = true
                self.onSlide?()
            }
        }
    }

    private func refresh() {
        nameLabel.stringValue = name
        let after = secondLine.width
        let room = maxWidth - 3 - 6 - (after > 0 ? 2 + after : 0)
        nameLabel.frame = NSRect(x: 3, y: floor((Self.height - 17) / 2), width: max(40, min(ceil(nameString.size().width) + 6, room)), height: 17)
        let line = secondLine
        let width = line.width > 0 ? line.start + line.width + 6 : nameLabel.frame.maxX + 6
        if frame.width != width { setFrameSize(NSSize(width: width, height: Self.height)) }
        setAccessibilityValue(text.isEmpty ? name : "\(name), \(text)")
        needsDisplay = true
        placeOverlay()
    }

    /// The logo and the light while an agent works; nothing otherwise.
    private func placeOverlay() {
        overlay.frame = bounds
        guard let working, !isHidden, let logo = secondLine.logo else { return overlay.show([:], dark: dark) }
        let label = nameLabel
        let item = WorkingOverlay.Item(agent: working, logo: logo, nameRect: label.frame, nameKey: name) { bounds in
            // The label as it draws itself.
            label.cell?.drawInterior(withFrame: bounds, in: label)
        }
        overlay.show([ObjectIdentifier(self): item], dark: dark)
    }

    override var isHidden: Bool { didSet { placeOverlay() } }
    override func viewDidChangeEffectiveAppearance() {
        nameLabel.textColor = Theme.own(.labelColor, Theme.label)
        needsDisplay = true
        placeOverlay()
    }

    /// Where the name is, in this view: the checks see it stay put.
    var nameRect: NSRect { nameLabel.frame }

    /// What follows the name says, for the checks and VoiceOver: "+4 −2", "1 conflict",
    /// "Changed on disk, not merged", in that order, or "" when it says nothing.
    var text: String {
        var parts: [String] = []
        if notMerged { parts.append("Changed on disk, not merged") } else if changes > 0 { parts.append("+\(added) \u{2212}\(removed)") }
        if conflicts > 0 { parts.append(conflicts == 1 ? "1 conflict" : "\(conflicts) conflicts") }
        return parts.joined(separator: ", ")
    }

    /// For the checks: how many changes and conflicts it counts, as the bar under the tabs said it,
    /// "2 changes, 1 conflict", or "" with none.
    var summary: String {
        var parts: [String] = []
        if changes > 0 { parts.append(changes == 1 ? "1 change" : "\(changes) changes") }
        if conflicts > 0 { parts.append(conflicts == 1 ? "1 conflict" : "\(conflicts) conflicts") }
        if notMerged { parts.append("Changed on disk, not merged") }
        return parts.joined(separator: ", ")
    }

    // MARK: Drawing

    private var dark: Bool { effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
    /// The green of "+4", the red of "−2", the amber of the conflicts. The tabs use them too.
    static func colors(dark: Bool) -> (green: NSColor, red: NSColor, amber: NSColor) {
        if let side = Theme.side(dark: dark) { return (NSColor(side.addedSign), NSColor(side.removed), NSColor(side.noteSign)) }
        return dark ? (NSColor(srgbRed: 0.247, green: 0.725, blue: 0.314, alpha: 1), NSColor(srgbRed: 0.937, green: 0.357, blue: 0.357, alpha: 1),
                NSColor(srgbRed: 0.824, green: 0.600, blue: 0.133, alpha: 1))
            : (NSColor(srgbRed: 0.102, green: 0.498, blue: 0.216, alpha: 1), NSColor(srgbRed: 0.812, green: 0.133, blue: 0.180, alpha: 1),
               NSColor(srgbRed: 0.604, green: 0.404, blue: 0.0, alpha: 1))
    }
    private var green: NSColor { Self.colors(dark: dark).green }
    private var red: NSColor { Self.colors(dark: dark).red }
    private var amber: NSColor { Self.colors(dark: dark).amber }
    static let digits = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)

    private var nameString: NSAttributedString {
        NSAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: Theme.label])
    }

    private func small(_ text: String, _ color: NSColor) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: Self.digits, .foregroundColor: color])
    }

    /// For the checks: the counts are drawn now.
    var countsShown: Bool { showsCounts }

    /// The counts show; not while an agent works: its logo alone says it, and the counts slide in after.
    private var showsCounts: Bool { !notMerged && changes > 0 && working == nil }
    private var showsLogo: Bool { showsCounts && writer != nil }

    /// Where each part after the name is: the counts (with the logo), the conflicts, the words for a
    /// write not merged; where they start, right of the name, and their width.
    private var secondLine: (counts: NSRect?, conflicts: NSRect?, notMerged: NSRect?, logo: NSRect?, start: CGFloat, width: CGFloat) {
        let y: CGFloat = (Self.height - 16) / 2
        let start = nameLabel.frame.maxX + 2
        var x = start
        var counts: NSRect?, conflictRect: NSRect?, notMergedRect: NSRect?, logo: NSRect?
        if showsCounts {
            var width: CGFloat = 5 + (showsLogo ? 12 + 5 : 0)
            width += small("+\(added)", green).size().width + 5 + small("\u{2212}\(removed)", red).size().width + 6
            counts = NSRect(x: x, y: y, width: ceil(width), height: 16)
            if showsLogo { logo = NSRect(x: x + 5, y: y + 2, width: 12, height: 12) }
            x += ceil(width) + 4
        } else if working != nil {
            // At work: the logo alone. With changes still to review it opens the review panel, as the counts do.
            logo = NSRect(x: x + 5, y: y + 2, width: 12, height: 12)
            if !notMerged, changes > 0 { counts = NSRect(x: x, y: y, width: 5 + 12 + 6, height: 16) }
            x += 5 + 12 + 6 + 4
        }
        if !showsCounts, notMerged {
            let width = ceil(small("Changed on disk, not merged", Theme.secondary).size().width) + 11
            notMergedRect = NSRect(x: x, y: y, width: width, height: 16)
            x += width + 4
        }
        if conflicts > 0 {
            let words = conflicts == 1 ? "1 conflict" : "\(conflicts) conflicts"
            let width = ceil(small(words, amber).size().width) + 11
            conflictRect = NSRect(x: x, y: y, width: width, height: 16)
            x += width
        }
        return (counts, conflictRect, notMergedRect, logo, start, x - start)
    }

    override func draw(_ dirtyRect: NSRect) {
        let line = secondLine
        func draw(_ string: NSAttributedString, at x: CGFloat, in rect: NSRect) {
            string.draw(at: NSPoint(x: x, y: rect.midY - string.size().height / 2))
        }
        if let counts = line.counts {
            if pressed {
                Theme.pick(dark: dark, NSColor(white: 0, alpha: 0.07), NSColor(white: 1, alpha: 0.10)) { $0.code }.setFill()
                NSBezierPath(roundedRect: counts, xRadius: 5, yRadius: 5).fill()
            }
        }
        if let counts = line.counts, showsCounts {
            var x = counts.minX + 5
            if let logo = line.logo {
                // While an agent works the overlay holds the logo, moving.
                if working == nil, let writer { Self.drawLogo(writer, in: logo, dark: dark) }
                x += 12 + 5
            }
            // Coming in: from 6 pt to the right, fading in.
            let into = countsIn
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current?.cgContext.setAlpha(into)
            x += (1 - into) * 6
            let plus = small("+\(added)", green)
            draw(plus, at: x, in: counts)
            draw(small("\u{2212}\(removed)", red), at: x + plus.size().width + 5, in: counts)
            NSGraphicsContext.restoreGraphicsState()
        }
        if let rect = line.notMerged { draw(small("Changed on disk, not merged", Theme.secondary), at: rect.minX + 5, in: rect) }
        if let rect = line.conflicts {
            draw(small(conflicts == 1 ? "1 conflict" : "\(conflicts) conflicts", amber), at: rect.minX + 5, in: rect)
        }
    }

    /// The writer's mark, drawn: Claude Code's mascot in its pixels, or Codex's prompt in a rounded square.
    static func drawLogo(_ writer: String, in rect: NSRect, dark: Bool, pose: Clawd.Pose = .still) {
        if writer != "codex" {
            return Clawd.draw(in: rect, flipped: NSGraphicsContext.current?.isFlipped ?? true, pose: pose)
        }
        let scale = rect.width / 14
        func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: rect.minX + x * scale, y: rect.minY + y * scale) }
        let path = NSBezierPath()
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        let square = NSBezierPath(roundedRect: rect.insetBy(dx: 0.6, dy: 0.6), xRadius: 3, yRadius: 3)
        square.lineWidth = 1.2
        Theme.secondary.setStroke()
        square.stroke()
        path.move(to: point(3.6, 4.6)); path.line(to: point(6.2, 7)); path.line(to: point(3.6, 9.4))
        path.move(to: point(7.6, 9.6)); path.line(to: point(10.6, 9.6))
        path.lineWidth = 1.3
        path.stroke()
    }

    // MARK: Clicks

    /// Where the counts are, in this view.
    var countsRect: NSRect? { secondLine.counts }
    /// Where the conflicts are, in this view.
    var conflictsRect: NSRect? { secondLine.conflicts }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let line = secondLine
        if let counts = line.counts, counts.insetBy(dx: -2, dy: -2).contains(point) {
            onCounts?()
        } else if let conflicts = line.conflicts, conflicts.insetBy(dx: -2, dy: -2).contains(point) {
            onConflicts?()
        } else {
            super.mouseDown(with: event)
        }
    }

    /// The title bar is dragged anywhere but on the counts and the conflicts.
    override var mouseDownCanMoveWindow: Bool { false }
}
