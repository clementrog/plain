import AppKit
import PlainKit
import QuartzCore

/// One send to an agent, from the click of ⇧⌘D until the agent's turn that took it ended.
///
/// It is pending from the snapshot of the text until the send went or did not. Once it went, the tab
/// shows the agent at work: its logo at the tab's right end, moving, and a pale light running slowly
/// over the name. It ends when Plain takes in a write of the file (the counts then come in), when the
/// agent's turn that holds the handoff ended (AgentTurns.swift), or with the tab. A write or the
/// turn's end that comes while it is still pending ends it before it shows.
@MainActor final class AgentWork {
    enum State: Equatable { case pending, working, ended }
    private(set) var state: State = .pending
    /// "claude" or "codex", once it went.
    private(set) var agent: String?
    /// The handoff file, on the Mac where the agent reads it: unique, its name holds the time.
    var handoff: String?
    /// What ended it, for the checks: "write", "stop", "replaced".
    private(set) var endedBy: String?
    /// The bars beside what it carried, made at the click and moved along with each edit (SentMarks.swift).
    var marks: SentMarks?

    fileprivate func went(_ agent: String) {
        guard state == .pending else { return }
        self.agent = agent
        state = .working
    }

    fileprivate func end(_ why: String) {
        guard state != .ended else { return }
        state = .ended
        endedBy = why
    }
}

extension Document {
    /// At the click, with the text as it is sent: a send begins.
    @discardableResult
    func beginSend() -> AgentWork {
        let work = AgentWork()
        work.marks = editorController.map { SentMarks(view: $0.editor.textView) }
        pendingWork = work
        return work
    }

    /// For the bars beside a send: each change from the agent's last version to the user's
    /// text (spaces too, with removals marked where the lines were), and each open note's
    /// lines. The handoff diff compares the same versions. Off the main thread.
    nonisolated static func sentRanges(path: String, text: String, yaml: Bool) -> [NSRange] {
        var ranges: [NSRange] = []
        // As the handoff's diff: from the agent's last version, or from nothing for a file Plain knows
        // no other version of.
        if let entry = SeenStore.read(path) {
            ranges += ChangeDiff.blocks(from: entry.other ?? "", to: text).map { $0.lines.length > 0 ? $0.lines : NSRange(location: $0.lines.location, length: 0) }
        }
        if !yaml {
            let string = text as NSString
            ranges += Styler.style(text).notes.map { string.lineRange(for: $0.range) }
        }
        return ranges.sorted { $0.location < $1.location }
    }

    /// It went: the tab shows the agent at work, unless its turn already ended.
    func sendWent(agent: String) {
        let work = pendingWork ?? AgentWork()
        work.went(agent)
        guard work.state == .working else {
            pendingWork = nil
            return
        }
        agentWork?.end("replaced")
        // At work before it is no longer pending: the watch of stops keeps its place in between, so a
        // stop recorded while the send was being delivered is still read.
        agentWork = work
        if pendingWork === work { pendingWork = nil }
        if let marks = work.marks, let view = editorController?.editor.textView {
            view.sentMarks?.remove()
            view.sentMarks = marks
            marks.show(tint: SentWave.color(of: agent))
        }
    }

    /// It did not go: nothing shows. A send that went before keeps showing.
    func sendDropped() {
        pendingWork = nil
    }

    /// Plain took in a write of the file, reloaded or merged: whoever is on it wrote.
    func agentWrote() {
        pendingWork?.end("write")
        guard let work = agentWork else { return }
        work.end("write")
        agentWork = nil
    }

    /// The agent's turn that holds this handoff ended.
    func agentTurnEnded(handoff: String) {
        if pendingWork?.handoff == handoff { pendingWork?.end("stop") }
        guard let work = agentWork, work.handoff == handoff else { return }
        work.end("stop")
        agentWork = nil
    }
}

/// The moving parts of an agent at work, over a view that draws the rest: for each item, the logo
/// (Clawd stepping and blinking, or Codex's still square) and a pale light running over the name.
/// Layers only, animated by Core Animation: nothing is drawn again while they move. The view draws
/// the name as usual and leaves the logo's place empty; these layers add the logo and the light.
/// Reduce Motion: the logo still, no light.
@MainActor final class WorkingOverlay: NSView {
    struct Item {
        var agent: String
        /// In this view.
        var logo: NSRect
        /// The name exactly as the host draws it, in the shine colour, made when its key changes.
        var nameRect: NSRect
        var nameKey: String
        var drawName: (NSRect) -> Void
    }

    private final class Parts {
        let logo = CALayer()
        let shine = CALayer()
        let band = CAGradientLayer()
        var nameKey = ""
        var agent = ""
    }

    private var parts: [ObjectIdentifier: Parts] = [:]
    /// For the checks: the items shown now.
    var shown: Int { parts.count }

    static let period: CFTimeInterval = 3.4
    private static var still: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    override init(frame: NSRect) {
        super.init(frame: frame)
        let root = CALayer()
        root.isGeometryFlipped = true
        root.masksToBounds = true
        layer = root
        wantsLayer = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The pale light's colour: Claude's orange, lightened.
    static func shine(dark: Bool) -> NSColor {
        dark ? NSColor(srgbRed: 1, green: 0.851, blue: 0.784, alpha: 1) : NSColor(srgbRed: 0.941, green: 0.706, blue: 0.604, alpha: 1)
    }

    func show(_ items: [ObjectIdentifier: Item], dark: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (key, old) in parts where items[key] == nil {
            old.logo.removeFromSuperlayer()
            old.shine.removeFromSuperlayer()
            parts[key] = nil
        }
        let scale = window?.backingScaleFactor ?? 2
        for (key, item) in items {
            let made = parts[key] ?? make(item, scale: scale)
            parts[key] = made
            if made.agent != item.agent { setLogo(made, item.agent, scale: scale) }
            made.logo.frame = item.logo
            let nameKey = "\(item.nameKey)|\(item.nameRect.size)|\(dark)|\(scale)"
            if made.nameKey != nameKey, !Self.still {
                made.nameKey = nameKey
                setShine(made, item, dark: dark, scale: scale)
            }
            made.shine.frame = item.nameRect
        }
        CATransaction.commit()
    }

    private func make(_ item: Item, scale: CGFloat) -> Parts {
        let made = Parts()
        made.logo.contentsGravity = .resizeAspect
        made.logo.contentsScale = scale
        made.shine.contentsScale = scale
        made.shine.contentsGravity = .topLeft
        made.shine.mask = made.band
        layer?.addSublayer(made.shine)
        layer?.addSublayer(made.logo)
        return made
    }

    private func setLogo(_ made: Parts, _ agent: String, scale: CGFloat) {
        made.agent = agent
        made.logo.removeAllAnimations()
        let size = NSSize(width: 12, height: 12)
        func picture(_ pose: Clawd.Pose) -> CGImage? {
            let image = agent == "codex"
                ? NSImage(size: size, flipped: true) { bounds in ChangesTitle.drawLogo("codex", in: bounds, dark: false); return true }
                : Clawd.image(size: size, pose: pose)
            var rect = NSRect(origin: .zero, size: size)
            return image.cgImage(forProposedRect: &rect, context: nil, hints: [.ctm: AffineTransform(scale: scale)])
        }
        made.logo.contents = picture(.still)
        guard agent != "codex", !Self.still else { return }
        // Its legs step in turn every 0.25 s; it blinks once in 2.6 s.
        var frames: [CGImage] = []
        for step in 0..<10 { if let frame = picture(step % 2 == 0 ? .stepA : .stepB) { frames.append(frame) } }
        if let blink = picture(.blink) { frames.append(blink) }
        guard frames.count == 11 else { return }
        let walk = CAKeyframeAnimation(keyPath: "contents")
        walk.values = frames
        walk.calculationMode = .discrete
        walk.keyTimes = (0...10).map { NSNumber(value: Double($0) * 0.25 / 2.6) } + [1]
        walk.duration = 2.6
        walk.repeatCount = .infinity
        made.logo.add(walk, forKey: "walk")
    }

    private func setShine(_ made: Parts, _ item: Item, dark: Bool, scale: CGFloat) {
        let size = item.nameRect.size
        guard size.width > 0, size.height > 0 else { return }
        // The name in the shine colour: drawn as the host draws it, then tinted.
        let image = NSImage(size: size, flipped: true) { bounds in
            item.drawName(bounds)
            Self.shine(dark: dark).setFill()
            bounds.fill(using: .sourceIn)
            return true
        }
        var rect = NSRect(origin: .zero, size: size)
        made.shine.contents = image.cgImage(forProposedRect: &rect, context: nil, hints: [.ctm: AffineTransform(scale: scale)])
        // A band 3 times the name's width, its bright middle running from left of the name to right of it.
        let width = size.width
        made.band.frame = CGRect(x: -width, y: 0, width: 3 * width, height: size.height)
        made.band.startPoint = CGPoint(x: 0, y: 0.5)
        made.band.endPoint = CGPoint(x: 1, y: 0.5)
        let clear = NSColor(white: 1, alpha: 0).cgColor, bright = NSColor(white: 1, alpha: 0.95).cgColor
        made.band.colors = [clear, clear, bright, clear, clear]
        made.band.locations = [0, 0.42, 0.5, 0.58, 1]
        made.band.removeAllAnimations()
        let run = CABasicAnimation(keyPath: "position.x")
        run.fromValue = -0.3 * width
        run.toValue = 1.3 * width
        run.duration = Self.period
        run.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        run.repeatCount = .infinity
        made.band.add(run, forKey: "run")
    }
}
