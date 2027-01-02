import AppKit
import PlainKit

/// Why a send did not go, for the pill that says it. One that went has no pill: the page plays
/// the wave (SentWave.swift).
enum HandoffTone: Equatable {
    /// A grey dot when the user chose to send nothing or there was nothing to send.
    case quiet
    /// An amber dot when some or all of the send did not go through and the user may have to act.
    case warning
}

/// What Send to Agent shows when nothing went, or not all of it: a pill at the bottom centre of the
/// window, over the text. It rises in, stays 5 s (as long as the pointer is on it), and drops out. A click
/// closes it. It never takes the keyboard. A new one replaces the one showing.
@MainActor final class HandoffToast: NSView {
    /// The pill showing now, for the checks.
    private(set) static weak var current: HandoffToast?

    let words: String
    let tone: HandoffTone
    private let label: NSTextField
    private var leaveTimer: DispatchWorkItem?
    private var tracking: NSTrackingArea?
    private var resizeObserver: NSObjectProtocol?
    private var animating = false
    private var leaving = false

    static let gap: CGFloat = 20
    private static let height: CGFloat = 36
    private static let ease = CAMediaTimingFunction(controlPoints: 0.2, 0, 0, 1)
    private static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Shows the words in the window.
    static func show(_ words: String, tone: HandoffTone, in window: NSWindow?) {
        guard let window, let content = window.contentView else { return }
        current?.removeNow()
        let room = min(760, content.bounds.width - 2 * 16) - inset
        let toast = HandoffToast(words: words, tone: tone, room: room)
        content.addSubview(toast)
        current = toast
        toast.enter()
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// The width around the text: the dot on the left.
    private static let inset: CGFloat = 14 + 8 + 8 + 16

    private static func line(_ words: String) -> NSAttributedString {
        NSAttributedString(string: words, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: Theme.label])
    }

    private init(words: String, tone: HandoffTone, room: CGFloat) {
        self.words = words
        self.tone = tone
        label = NSTextField(labelWithAttributedString: Self.line(words))
        label.maximumNumberOfLines = 3
        label.lineBreakMode = .byWordWrapping
        label.preferredMaxLayoutWidth = max(120, room)
        let text = label.fittingSize
        let height = max(Self.height, ceil(text.height) + 18)
        let width = ceil(min(text.width, max(120, room))) + Self.inset
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))
        wantsLayer = true
        let left: CGFloat = 14 + 8 + 8
        label.frame = NSRect(x: left, y: floor((height - text.height) / 2), width: ceil(min(text.width, max(120, room))), height: ceil(text.height))
        addSubview(label)
        shadow = {
            let shadow = NSShadow()
            shadow.shadowColor = NSColor(white: 0, alpha: 0.2)
            shadow.shadowBlurRadius = 16
            shadow.shadowOffset = NSSize(width: 0, height: -6)
            return shadow
        }()
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(words)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// How long it stays once in, to be read.
    let stay: TimeInterval = 5

    // MARK: Place

    /// Bottom centre of the window's content, `gap` above its bottom edge.
    private var restingOrigin: NSPoint {
        guard let superview else { return frame.origin }
        let bounds = superview.bounds
        let x = round(max(16, bounds.midX - frame.width / 2))
        let y = superview.isFlipped ? bounds.maxY - Self.gap - frame.height : bounds.minY + Self.gap
        return NSPoint(x: x, y: y)
    }

    /// The same place, `by` points lower.
    private func lowered(_ origin: NSPoint, by: CGFloat) -> NSPoint {
        NSPoint(x: origin.x, y: origin.y + (superview?.isFlipped == true ? by : -by))
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
        resizeObserver = nil
        guard let superview else { return }
        // The editor's content lays out its editor only: the pill follows the window itself.
        superview.postsFrameChangedNotifications = true
        resizeObserver = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: superview, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.animating else { return }
                self.setFrameOrigin(self.restingOrigin)
            }
        }
    }

    // MARK: Motion

    private func enter() {
        let rest = restingOrigin
        alphaValue = 0
        let still = Self.reduceMotion
        setFrameOrigin(still ? rest : lowered(rest, by: 10))
        if !still, let layer {
            // Scale about its centre: the layer's anchor is its corner.
            let center = CATransform3DMakeTranslation(bounds.midX, bounds.midY, 0)
            let back = CATransform3DMakeTranslation(-bounds.midX, -bounds.midY, 0)
            let scale = CABasicAnimation(keyPath: "transform")
            scale.fromValue = CATransform3DConcat(CATransform3DConcat(back, CATransform3DMakeScale(0.96, 0.96, 1)), center)
            scale.toValue = CATransform3DIdentity
            scale.duration = 0.25
            scale.timingFunction = Self.ease
            layer.add(scale, forKey: "enter")
        }
        animating = true
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.25
            context.timingFunction = Self.ease
            animator().alphaValue = 1
            if !still { animator().setFrameOrigin(rest) }
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.leaving else { return }
                self.animating = false
                self.setFrameOrigin(self.restingOrigin)
                self.scheduleLeave(after: self.stay)
            }
        })
    }

    private func scheduleLeave(after delay: TimeInterval) {
        leaveTimer?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.leave() }
        leaveTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Fades out and drops a few points, then goes.
    func leave() {
        guard !leaving else { return }
        leaving = true
        animating = true
        leaveTimer?.cancel()
        let still = Self.reduceMotion
        let down = lowered(frame.origin, by: 6)
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.15
            context.timingFunction = Self.ease
            animator().alphaValue = 0
            if !still { animator().setFrameOrigin(down) }
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated { self?.removeNow() }
        })
    }

    /// Gone at once: a new pill takes its place.
    private func removeNow() {
        leaving = true
        leaveTimer?.cancel()
        if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
        resizeObserver = nil
        removeFromSuperview()
        if Self.current === self { Self.current = nil }
    }

    // MARK: Pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    /// The pointer on it keeps it; it leaves a moment after the pointer does.
    override func mouseEntered(with event: NSEvent) {
        guard !leaving else { return }
        leaveTimer?.cancel()
    }

    override func mouseExited(with event: NSEvent) {
        guard !leaving, !animating else { return }
        scheduleLeave(after: 1.5)
    }

    /// Its label too: a click anywhere on it closes it.
    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func mouseDown(with event: NSEvent) { leave() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }

    // MARK: Drawing

    private var dark: Bool { effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: min(bounds.height / 2, 18), yRadius: min(bounds.height / 2, 18))
        Theme.pick(dark: dark, .white, NSColor(srgbRed: 0.149, green: 0.153, blue: 0.169, alpha: 1)) { $0.panel }.setFill()
        shape.fill()
        Theme.pick(dark: dark, NSColor(white: 0, alpha: 0.10), NSColor(white: 1, alpha: 0.10)) { $0.line }.setStroke()
        shape.lineWidth = 1
        shape.stroke()

        let color = tone == .warning ? ChangesTitle.colors(dark: dark).amber : Theme.dim
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: 14, y: round(bounds.midY - 4), width: 8, height: 8)).fill()
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}
