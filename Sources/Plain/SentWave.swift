import AppKit
import CoreImage
import PlainKit
import QuartzCore

/// What the page does once Send to Agent went: a soft lift runs down the lines, top to bottom, a band
/// of the agent's colour runs down with it, and the page blurs and fades a breath before it is sharp
/// again. About 0.85 s, then gone.
///
/// It plays on a picture of the page, never on the text: a snapshot of what the window shows, cut into
/// strips at each line's top, over an opaque cover of the page's colour, so the live text never shows
/// through while the strips fade. Anything that would change what the page shows ends it at once:
/// a key, a click, a scroll, an edit, a new selection, a resize, the window leaving the front.
@MainActor final class SentWave: NSView {
    /// The wave playing now, for the checks.
    private(set) static weak var current: SentWave?
    /// How many waves started, for the checks.
    static var played = 0

    /// Where the strips are cut, from the top of the page's visible part: sorted, the first 0, the last its height.
    private(set) var edges: [CGFloat] = []
    private let group = CALayer()
    private var watching: [NSObjectProtocol] = []
    private var monitor: Any?
    private var ended = false

    static let lift: CGFloat = 4
    static let length: TimeInterval = 0.85

    /// The agent's colour, for the band: Claude's orange, Codex's grey.
    static func color(of agent: String) -> NSColor {
        agent == "codex" ? NSColor.secondaryLabelColor : Clawd.orange
    }

    /// Plays it over the editor's visible page. Nothing under Reduce Motion.
    @discardableResult
    static func play(over editor: PlainEditorView, agent: String) -> Bool {
        current?.end()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, editor.window != nil else { return false }
        let text = editor.textView
        let visible = text.visibleRect
        guard visible.width > 1, visible.height > 1,
              let picture = text.bitmapImageRepForCachingDisplay(in: visible) else { return false }
        text.cacheDisplay(in: visible, to: picture)
        guard let image = picture.cgImage else { return false }
        let wave = SentWave(frame: editor.contentView.frame)
        wave.edges = edges(of: editor, visible: visible)
        editor.addSubview(wave, positioned: .above, relativeTo: editor.contentView)
        wave.start(image: image, scale: CGFloat(image.height) / visible.height,
                   background: text.backgroundColor, band: color(of: agent))
        wave.watch(editor)
        current = wave
        played += 1
        return true
    }

    /// The tops of the lines in view, from the top of the view, sorted and without doubles: the cells
    /// of a wrapped table start their lines at the same height, out of the glyphs' order.
    static func edges(of editor: PlainEditorView, visible: NSRect) -> [CGFloat] {
        let layout = editor.layoutManager, container = editor.container
        let origin = editor.textView.textContainerOrigin
        let glyphs = layout.glyphRange(forBoundingRect: visible.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
        var tops: [CGFloat] = [0, visible.height]
        layout.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, _, _ in
            let top = rect.minY + origin.y - visible.minY
            if top > 0, top < visible.height { tops.append(top) }
        }
        var edges: [CGFloat] = []
        for top in tops.sorted() where edges.last.map({ top - $0 >= 1 }) ?? true { edges.append(top) }
        if let last = edges.last, last < visible.height { edges[edges.count - 1] = visible.height }
        return edges
    }

    /// For the checks: a strip is lifted off its place right now, as drawn on screen.
    var lifting: Bool {
        group.sublayers?.contains { (($0.presentation()?.value(forKeyPath: "transform.translation.y") as? CGFloat) ?? 0) < -0.5 } == true
    }

    private override init(frame: NSRect) {
        super.init(frame: frame)
        // A layer of its own, not AppKit's: the strips are its sublayers.
        let root = CALayer()
        root.isGeometryFlipped = true
        layer = root
        wantsLayer = true
        layerUsesCoreImageFilters = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var acceptsFirstResponder: Bool { false }

    private func start(image: CGImage, scale: CGFloat, background: NSColor, band color: NSColor) {
        guard let root = layer else { return }
        let size = bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The cover: the page's colour, opaque, under everything.
        root.backgroundColor = background.cgColor
        root.masksToBounds = true
        group.frame = CGRect(origin: .zero, size: size)
        group.masksToBounds = true
        root.addSublayer(group)
        let now = CACurrentMediaTime()
        let ease = CAMediaTimingFunction(controlPoints: 0.3, 0, 0.2, 1)
        for (top, bottom) in zip(edges, edges.dropFirst()) {
            let pixels = CGRect(x: 0, y: (top * scale).rounded(), width: CGFloat(image.width),
                                height: ((bottom - top) * scale).rounded())
            guard pixels.height > 0, let piece = image.cropping(to: pixels) else { continue }
            let strip = CALayer()
            strip.frame = CGRect(x: 0, y: top, width: size.width, height: bottom - top)
            strip.contents = piece
            strip.contentsGravity = .resize
            group.addSublayer(strip)
            let lift = CAKeyframeAnimation(keyPath: "transform.translation.y")
            lift.values = [0, -Self.lift, 0]
            lift.keyTimes = [0, 0.35, 1]
            lift.duration = 0.48
            lift.beginTime = now + Double(top / max(size.height, 1)) * 0.34
            lift.timingFunctions = [ease, ease]
            lift.fillMode = .backwards
            strip.add(lift, forKey: "lift")
        }
        // The blur and the fade, on the strips only: the cover stays opaque.
        if let blur = CIFilter(name: "CIGaussianBlur") {
            blur.setValue(0, forKey: kCIInputRadiusKey)
            blur.name = "blur"
            group.filters = [blur]
            let soft = CAKeyframeAnimation(keyPath: "filters.blur.inputRadius")
            soft.values = [0, 1.5, 0]
            soft.keyTimes = [0, NSNumber(value: 80.0 / 380), 1]
            soft.duration = 0.38
            group.add(soft, forKey: "blur")
        }
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1, 0.6, 1]
        fade.keyTimes = [0, NSNumber(value: 80.0 / 380), 1]
        fade.duration = 0.38
        group.add(fade, forKey: "fade")
        // The band of the agent's colour, 14%, running down the page.
        let band = CAGradientLayer()
        band.colors = [color.withAlphaComponent(0).cgColor, color.withAlphaComponent(0.14).cgColor, color.withAlphaComponent(0).cgColor]
        band.startPoint = CGPoint(x: 0.5, y: 0)
        band.endPoint = CGPoint(x: 0.5, y: 1)
        band.frame = CGRect(x: 0, y: -160, width: size.width, height: 160)
        root.addSublayer(band)
        let run = CABasicAnimation(keyPath: "position.y")
        run.fromValue = -80
        run.toValue = size.height + 80
        run.duration = 0.62
        run.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.6, 1)
        band.add(run, forKey: "run")
        CATransaction.commit()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.length) { [weak self] in self?.end() }
    }

    /// Ends it at whatever would change the page under the picture.
    private func watch(_ editor: PlainEditorView) {
        let center = NotificationCenter.default
        let text = editor.textView
        editor.contentView.postsBoundsChangedNotifications = true
        editor.postsFrameChangedNotifications = true
        let stop: @Sendable (Notification) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.end() } }
        watching = [
            center.addObserver(forName: NSView.boundsDidChangeNotification, object: editor.contentView, queue: .main, using: stop),
            center.addObserver(forName: NSView.frameDidChangeNotification, object: editor, queue: .main, using: stop),
            center.addObserver(forName: NSTextStorage.didProcessEditingNotification, object: text.textStorage, queue: .main, using: stop),
            center.addObserver(forName: NSTextView.didChangeSelectionNotification, object: text, queue: .main, using: stop),
            // A click in another app: its window may not change, but Plain is no longer in front.
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main, using: stop),
        ]
        if let window = editor.window {
            watching += [
                center.addObserver(forName: NSWindow.didResignMainNotification, object: window, queue: .main, using: stop),
                center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main, using: stop),
                center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main, using: stop),
            ]
        }
        // A key or a click ends it before the event reaches the text: what it does then shows.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { [weak self] event in
            self?.end()
            return event
        }
    }

    /// Gone at once.
    func end() {
        guard !ended else { return }
        ended = true
        watching.forEach(NotificationCenter.default.removeObserver)
        watching = []
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        removeFromSuperview()
        if Self.current === self { Self.current = nil }
    }
}
