import AppKit
import CoreImage
import PlainKit
import QuartzCore

/// Review Edits: the agent's changes as a unified diff, in a panel on the right of the window, beside
/// the text. Opened from the counts in the title, Edit > Review Edits (⌥⌘R) or the ⌘K palette.
///
/// Each run of changed lines is one block under the heading it sits in, the heading shown once per
/// section: the old lines with "−" on a light red fill, then the new lines with "+" on a light green
/// fill, the changed words a little darker, the line number once. The selected block is the change
/// in focus in the text too; under it only, Put Back (Delete) and Keep (Return). ↑ ↓ move, Esc
/// closes, ⌥⌘Y keeps all. A block leaves in one move once kept or put back; the text answers with a
/// light that runs across it. When nothing is left the panel closes by itself.
final class ReviewPanel: NSView {
    static let width: CGFloat = 380

    weak var editor: PlainEditorView?
    /// Keep All: the host makes every change seen. The panel has checked it shows what is there.
    var onKeepAll: (() -> Void)?
    var onClose: (() -> Void)?

    /// The blocks shown, in order, and the one selected.
    private(set) var shown: [ChangeMarks.DiffBlock] = []
    private(set) var selected = 0

    /// What does not move while the panel narrows: 380 pt wide, from its left edge.
    let content = FlippedView()
    private let header = PanelHeader()
    let scroll = NSScrollView()
    let list = DiffListView()
    /// While a Keep or Put Back of the panel's own runs: its reload is the panel's.
    private var acting = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(editor: PlainEditorView) {
        self.editor = editor
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 400))
        wantsLayer = true
        layer?.masksToBounds = true
        content.wantsLayer = true
        addSubview(content)
        content.addSubview(header)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder
        scroll.documentView = list
        scroll.documentCursor = .arrow
        content.addSubview(scroll)
        list.panel = self
        header.keepAll.action = { [weak self] in self?.keepAll() }
        header.close.action = { [weak self] in self?.onClose?() }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Review Edits")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        content.frame = NSRect(x: 0, y: 0, width: Self.width, height: bounds.height)
        header.frame = NSRect(x: 0, y: 0, width: Self.width, height: PanelHeader.height)
        scroll.frame = NSRect(x: 0, y: PanelHeader.height, width: Self.width, height: max(0, bounds.height - PanelHeader.height))
        list.relayout()
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.page.setFill()
        dirtyRect.fill()
        // The line at its left, fading as it closes.
        let paint = Paint(self)
        paint.line.withAlphaComponent(paint.line.alphaComponent * min(1, bounds.width / Self.width)).setFill()
        NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    override func viewDidChangeEffectiveAppearance() { refreshLook() }

    /// The font of View > Font or the appearance changed: drawn again.
    func refreshLook() {
        needsDisplay = true
        header.needsDisplay = true
        list.rebuild()
    }

    // MARK: What it shows

    /// The changes as they are now; the selection stays on the same change when it is still there.
    func reload(selecting wanted: ChangeMarks.DiffBlock? = nil, gap: (at: Int, height: CGFloat)? = nil) {
        guard let marks = editor?.changeMarks else { return }
        let new = marks.diffBlocks
        let keep = wanted ?? (shown.indices.contains(selected) ? shown[selected] : nil)
        let unchanged = new == shown
        shown = new
        selected = keep.flatMap { kept in new.firstIndex { $0.same(as: kept) } } ?? min(selected, max(0, new.count - 1))
        if !unchanged || gap != nil { list.rebuild(gap: gap) } else { list.selectionChanged() }
        marks.panelBlock = shown.indices.contains(selected) ? shown[selected].block : nil
        header.keepAll.isHidden = shown.isEmpty
    }

    /// The changes changed (a write, an edit, an undo): shown as they are now. Its own Keep and Put
    /// Back reload it themselves.
    func changesChanged() {
        guard !acting else { return }
        reload()
        // A disk rewrite may remove every change. Leave the panel and its keyboard focus in
        // place; explicit Keep and Put Back still close it when the last change is decided.
    }

    /// The panel shows exactly the changes there are now: what an action acts on.
    /// Compared with what was on screen before the changes are found again: finding them tells the
    /// host, which would show the new ones first.
    private func showsCurrent() -> Bool {
        guard let marks = editor?.changeMarks else { return false }
        let onScreen = shown
        acting = true
        marks.computeNow()
        acting = false
        let current = marks.diffBlocks
        return !onScreen.isEmpty && current.count == onScreen.count && zip(current, onScreen).allSatisfy { $0.same(as: $1) }
    }

    /// The changes changed under an action: shown as they are, and the panel closes when none is left.
    private func showChanged() {
        reload()
        if shown.isEmpty { onClose?() }
    }

    func select(_ index: Int, reveal: Bool = true) {
        guard shown.indices.contains(index) else { return }
        selected = index
        list.selectionChanged()
        editor?.changeMarks.panelBlock = shown[index].block
        if reveal { revealInText(shown[index]) }
    }

    /// The text scrolls to the change, to the middle of the window when it is out of view.
    private func revealInText(_ shownBlock: ChangeMarks.DiffBlock) {
        guard let editor, let storage = editor.textView.textStorage else { return }
        let marks = editor.changeMarks
        guard marks.blocks.indices.contains(shownBlock.block) else { return }
        let lines = marks.blocks[shownBlock.block].lines
        let text = storage.string as NSString
        let range = lines.length > 0 ? lines : text.lineRange(for: NSRange(location: min(lines.location, max(0, text.length - 1)), length: 0))
        let view = editor.textView
        guard text.length > 0, let first = marks.paragraphRects(range).first ?? marks.wordRects([range]).first else {
            return view.scrollRangeToVisible(NSRange(location: lines.location, length: 0))
        }
        let visible = view.visibleRect
        if visible.insetBy(dx: 0, dy: 24).contains(NSRect(x: visible.midX, y: first.minY, width: 1, height: min(first.height, visible.height - 48))) { return }
        let clip = editor.contentView
        let target = view.convert(NSPoint(x: 0, y: first.minY - visible.height / 3), to: clip)
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: clip.bounds.minX, y: target.y), size: clip.bounds.size)).origin)
        editor.reflectScrolledClipView(clip)
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch event.keyCode {
        case 125 where modifiers.isEmpty: move(1)
        case 126 where modifiers.isEmpty: move(-1)
        case 36 where modifiers.isEmpty, 76 where modifiers.isEmpty: act(keep: true)
        case 51 where modifiers.isEmpty, 117 where modifiers.isEmpty: act(keep: false)
        case 53: onClose?()
        default: super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) { onClose?() }

    /// ⌥⌘Y while the panel has the keys: its Keep All.
    @objc func markAsSeen(_ sender: Any?) { keepAll() }

    /// View > Show Contents (⌃⌘S) while the panel has the keys: the text's card, the keys staying here.
    @objc func toggleContents(_ sender: Any?) { editor?.textView.toggleContents(sender) }

    /// Go to Section (⇧⌘O) while the panel has the keys: the text's, which takes them back.
    @objc func showHeadings(_ sender: Any?) {
        guard let editor else { return }
        window?.makeFirstResponder(editor.textView)
        editor.textView.showHeadings(sender)
    }

    /// The text's own items the panel passes on are on, and named, as the text says.
    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if let editor, item.action == #selector(toggleContents(_:)) || item.action == #selector(showHeadings(_:)) {
            return editor.textView.validateMenuItem(item)
        }
        return true
    }

    /// ⌘K while the panel has the keys: the palette of the text, which takes them back.
    @objc func showCommands(_ sender: Any?) {
        guard let editor else { return }
        window?.makeFirstResponder(editor.textView)
        editor.showCommands()
    }

    private func move(_ step: Int) {
        guard !shown.isEmpty else { return }
        select((selected + step + shown.count) % shown.count)
        list.scrollToSelected()
    }

    /// The panel takes the keys: a click on it.
    func takeKeys() {
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
    }

    // MARK: Keep, Put Back, Keep All

    /// Keep or Put Back of the selected block, then the next one is selected. Acts only on the
    /// changes it shows: when they changed meanwhile, it shows them and does nothing.
    func act(keep: Bool) {
        guard let editor, shown.indices.contains(selected) else { return }
        guard keep || editor.textView.isEditable else { return NSSound.beep() }
        guard showsCurrent(), shown.indices.contains(selected) else { return showChanged() }
        let marks = editor.changeMarks
        let index = selected
        let target = shown[index]
        let next = shown.count > 1 ? shown[index + 1 < shown.count ? index + 1 : index - 1] : nil
        // The block, and its heading when it is the last of its section, leave as they look now.
        let leaving = list.leave(index)
        let motion = TextMotion(editor: editor, keep: keep)
        motion.before(block: target.block)
        acting = true
        var restored: (lines: NSRange, words: [NSRange])?
        if keep { marks.keepBlock(target.block) } else { restored = marks.putBackBlock(target.block) }
        marks.computeNow()
        acting = false
        motion.after(restored: restored)
        reload(selecting: next, gap: leaving)
        if let next, let at = shown.firstIndex(where: { $0.same(as: next) }) { select(at) }
        list.closeGap()
        if shown.isEmpty {
            // Once the block is gone, the panel closes by itself.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                guard let self, self.shown.isEmpty else { return }
                self.onClose?()
            }
        }
    }

    /// Keep All: the whole page answers green, then every change is seen. Only the changes shown.
    func keepAll() {
        guard !shown.isEmpty else { return }
        guard showsCurrent() else { return showChanged() }
        onKeepAll?()
    }

    /// Keep All, from the panel or ⌥⌘Y anywhere while it is open: before the changes go.
    func playKeepAll() {
        guard let editor else { return }
        TextMotion(editor: editor, keep: true).keepAll()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.shown.isEmpty else { return }
            self.onClose?()
        }
    }
}

/// A view whose y runs down, as the panel's.
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

// MARK: Review panel colours

/// The review panel's light and dark colours.
struct Paint {
    let dark: Bool
    init(_ view: NSView) { dark = view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }

    private func pick(_ light: NSColor, _ dark: NSColor, _ themed: (ThemeFile.Side) -> ThemeFile.Color) -> NSColor {
        Theme.pick(dark: self.dark, light, dark, themed)
    }
    private static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
    }

    var page: NSColor { Theme.page }
    var ink: NSColor { pick(Self.rgb(29, 29, 31), Self.rgb(232, 232, 234)) { $0.text } }
    var ink2: NSColor { pick(Self.rgb(58, 58, 60), Self.rgb(201, 201, 204)) { $0.muted } }
    var grey: NSColor { pick(Self.rgb(134, 134, 139), Self.rgb(141, 142, 147)) { $0.muted } }
    var faint: NSColor { pick(Self.rgb(184, 184, 189), Self.rgb(92, 93, 98)) { $0.muted.at(0.7) } }
    var supporting: NSColor { pick(Self.rgb(94, 96, 102), Self.rgb(164, 166, 171)) { $0.muted } }
    var line: NSColor { pick(Self.rgb(0, 0, 0, 0.08), Self.rgb(255, 255, 255, 0.08)) { $0.line } }
    var hover: NSColor { pick(Self.rgb(27, 28, 31, 0.04), Self.rgb(255, 255, 255, 0.05)) { $0.hover } }
    var pressed: NSColor { pick(Self.rgb(27, 28, 31, 0.08), Self.rgb(255, 255, 255, 0.10)) { $0.code } }
    var border: NSColor { pick(Self.rgb(27, 28, 31, 0.16), Self.rgb(255, 255, 255, 0.16)) { $0.line } }
    var keyBg: NSColor { pick(Self.rgb(27, 28, 31, 0.06), Self.rgb(255, 255, 255, 0.09)) { $0.code } }
    var green: NSColor { pick(Self.rgb(26, 127, 55), Self.rgb(63, 185, 80)) { $0.addedSign } }
    var red: NSColor { pick(Self.rgb(194, 53, 63), Self.rgb(239, 138, 138)) { $0.removed } }
    var addBg: NSColor { pick(Self.rgb(45, 164, 78, 0.08), Self.rgb(63, 185, 80, 0.10)) { $0.addedRow } }
    var addBgDim: NSColor { pick(Self.rgb(45, 164, 78, 0.045), Self.rgb(63, 185, 80, 0.06)) { $0.addedRow.at($0.addedRow.alpha / 2) } }
    var addWord: NSColor { pick(Self.rgb(45, 164, 78, 0.24), Self.rgb(63, 185, 80, 0.28)) { $0.addedWords } }
    var delBg: NSColor { pick(Self.rgb(209, 36, 47, 0.06), Self.rgb(239, 91, 91, 0.08)) { $0.removedRow } }
    var delBgDim: NSColor { pick(Self.rgb(209, 36, 47, 0.035), Self.rgb(239, 91, 91, 0.05)) { $0.removedRow.at($0.removedRow.alpha / 2) } }
    var delWord: NSColor { pick(Self.rgb(209, 36, 47, 0.18), Self.rgb(239, 91, 91, 0.24)) { $0.removedWords } }
    /// In the text: the change in focus's fill, the bar beside it, the dash of lines removed.
    var focusFill: NSColor { pick(Self.rgb(45, 164, 78, 0.16), Self.rgb(63, 185, 80, 0.22)) { $0.addedTint } }
    var bar: NSColor { pick(NSColor(srgbRed: 0.176, green: 0.643, blue: 0.306, alpha: 1), NSColor(srgbRed: 0.247, green: 0.725, blue: 0.314, alpha: 1)) { $0.added } }
    var dash: NSColor { pick(NSColor(srgbRed: 0.820, green: 0.141, blue: 0.184, alpha: 1), NSColor(srgbRed: 0.937, green: 0.357, blue: 0.357, alpha: 1)) { $0.removed } }
    var sweepKeep: NSColor { pick(Self.rgb(45, 164, 78, 0.22), Self.rgb(63, 185, 80, 0.26)) { $0.added.at(0.24) } }
    var sweepBack: NSColor { pick(Self.rgb(209, 36, 47, 0.16), Self.rgb(239, 91, 91, 0.22)) { $0.removed.at(0.2) } }
}

// MARK: Motion

/// A CSS `cubic-bezier` curve.
struct Curve {
    let x1, y1, x2, y2: CGFloat
    /// cubic-bezier(0.2, 0, 0, 1): heights and widths.
    static let standard = Curve(x1: 0.2, y1: 0, x2: 0, y2: 1)
    /// CSS ease-out: fades.
    static let easeOut = Curve(x1: 0, y1: 0, x2: 0.58, y2: 1)
    /// cubic-bezier(0.4, 0, 0.2, 1): the light across the text.
    static let sweep = Curve(x1: 0.4, y1: 0, x2: 0.2, y2: 1)

    func callAsFunction(_ t: CGFloat) -> CGFloat {
        guard t > 0 else { return 0 }
        guard t < 1 else { return 1 }
        func at(_ s: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat { 3 * (1 - s) * (1 - s) * s * a + 3 * (1 - s) * s * s * b + s * s * s }
        var low: CGFloat = 0, high: CGFloat = 1, s = t
        for _ in 0..<24 {
            let x = at(s, x1, x2)
            if abs(x - t) < 0.0005 { break }
            if x < t { low = s } else { high = s }
            s = (low + high) / 2
        }
        return at(s, y1, y2)
    }

    var media: CAMediaTimingFunction { CAMediaTimingFunction(controlPoints: Float(x1), Float(y1), Float(x2), Float(y2)) }
}

/// Calls a frame on every refresh of the screen until it says it is done.
final class Ticker: NSObject {
    private var link: CADisplayLink?
    private var timer: Timer?
    private var frame: (() -> Bool)?

    /// `frame` returns false when it is done. It runs once now.
    func run(on view: NSView, _ frame: @escaping () -> Bool) {
        stop()
        guard frame() else { return }
        self.frame = frame
        if view.window != nil {
            let link = view.displayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            self.link = link
        } else {
            timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
        }
    }

    @objc private func tick() {
        if frame?() != true { stop() }
    }

    var isRunning: Bool { frame != nil }

    func stop() {
        link?.invalidate()
        link = nil
        timer?.invalidate()
        timer = nil
        frame = nil
    }
}

private var still: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

/// A layer-hosting view that shows a picture and plays animations on it: what leaves the panel, or
/// moves in the text. Never takes a click.
final class MotionView: NSView {
    let root = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        root.isGeometryFlipped = true
        layer = root
        wantsLayer = true
        layerUsesCoreImageFilters = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// A picture of part of a view, as it draws now.
    static func picture(of view: NSView, in rect: NSRect) -> CGImage? {
        let rect = rect.intersection(view.bounds)
        guard rect.width >= 1, rect.height >= 1, let rep = view.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
        view.cacheDisplay(in: rect, to: rep)
        return rep.cgImage
    }

    /// A layer with that picture, at `frame` in this view.
    func add(_ image: CGImage?, at frame: NSRect, scale: CGFloat) -> CALayer {
        let layer = CALayer()
        layer.frame = frame
        layer.contents = image
        layer.contentsGravity = .resize
        layer.contentsScale = scale
        root.addSublayer(layer)
        return layer
    }

    /// Fades a layer, with a blur when `blur` is not nil (none under Reduce Motion).
    static func fade(_ layer: CALayer, from: Float, to: Float, blur: (from: CGFloat, to: CGFloat)?, duration: CFTimeInterval, curve: Curve) {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = from
        fade.toValue = to
        fade.duration = duration
        fade.timingFunction = curve.media
        layer.opacity = to
        layer.add(fade, forKey: "fade")
        guard let blur, !still, let filter = CIFilter(name: "CIGaussianBlur") else { return }
        filter.setValue(blur.to, forKey: kCIInputRadiusKey)
        filter.name = "blur"
        layer.filters = [filter]
        let soft = CABasicAnimation(keyPath: "filters.blur.inputRadius")
        soft.fromValue = blur.from
        soft.toValue = blur.to
        soft.duration = duration
        soft.timingFunction = curve.media
        layer.add(soft, forKey: "blur")
    }
}

// MARK: The motion in the text

/// What the text does at a Keep or a Put Back from the panel. Nothing in it moves: layers over the
/// text, in the text view, gone after 0.45 s. Keep: the green fill of the change fades, its bar too,
/// and a band of green light runs once across its paragraphs, left to right. Put Back: the agent's
/// words fade out with a blur where they stood, the old words come back out of a blur, the bar fades,
/// and a red light runs once across the paragraphs, right to left. Reduce Motion: fades only.
final class TextMotion {
    private weak var editor: PlainEditorView?
    private let keep: Bool
    private var fills: [NSRect] = []
    private var bars: [(rect: NSRect, color: NSColor)] = []
    private var departs: [(rect: NSRect, image: CGImage?)] = []
    private var paragraphs: [NSRect] = []
    private var arrives: [(rect: NSRect, image: CGImage?)] = []

    init(editor: PlainEditorView, keep: Bool) {
        self.editor = editor
        self.keep = keep
    }

    /// What the change looks like before: its fill, its bar, the agent's words.
    func before(block index: Int) {
        guard let editor else { return }
        let marks = editor.changeMarks, view = editor.textView
        guard marks.blocks.indices.contains(index) else { return }
        let block = marks.blocks[index]
        let paint = Paint(view)
        let words = marks.wordRects(block.added)
        if let bar = marks.bar(of: block) { bars.append((bar, paint.bar)) } else if let dash = marks.dash(of: block) { bars.append((dash, paint.dash)) }
        if keep {
            fills = words
            paragraphs = marks.paragraphRects(block.lines)
        } else {
            departs = words.map { ($0, MotionView.picture(of: view, in: $0)) }
        }
    }

    /// After a Put Back: the old words where they are now.
    func after(restored: (lines: NSRange, words: [NSRange])?) {
        guard let editor else { return play() }
        if let restored {
            let marks = editor.changeMarks, view = editor.textView
            view.layoutManager?.ensureLayout(forCharacterRange: restored.lines)
            paragraphs = marks.paragraphRects(restored.lines)
            arrives = marks.wordRects(restored.words).map { ($0, MotionView.picture(of: view, in: $0)) }
        }
        play()
    }

    /// Keep All: every change on screen answers green.
    func keepAll() {
        guard let editor else { return }
        let marks = editor.changeMarks
        let paint = Paint(editor.textView)
        for index in marks.visibleBlocks {
            let block = marks.blocks[index]
            if index == marks.panelBlock { fills += marks.wordRects(block.added) }
            if let bar = marks.bar(of: block) { bars.append((bar, paint.bar)) } else if let dash = marks.dash(of: block) { bars.append((dash, paint.dash)) }
            paragraphs += marks.paragraphRects(block.lines)
        }
        play()
    }

    private func play() {
        guard let editor, editor.window != nil else { return }
        let view = editor.textView
        let all = fills + bars.map(\.rect) + departs.map(\.rect) + paragraphs + arrives.map(\.rect)
        guard let union = all.first.map({ all.dropFirst().reduce($0) { $0.union($1) } }) else { return }
        let frame = union.insetBy(dx: -4, dy: -4).intersection(view.bounds.insetBy(dx: -40, dy: 0))
        guard !frame.isEmpty else { return }
        let motion = MotionView(frame: frame)
        view.addSubview(motion)
        let scale = view.window?.backingScaleFactor ?? 2
        func local(_ rect: NSRect) -> NSRect { rect.offsetBy(dx: -frame.minX, dy: -frame.minY) }
        let paint = Paint(view)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Put Back: the old words out of a blur, over a cover of the page.
        for arrive in arrives {
            let cover = CALayer()
            cover.frame = local(arrive.rect)
            cover.backgroundColor = view.backgroundColor.cgColor
            motion.root.addSublayer(cover)
            let words = motion.add(arrive.image, at: local(arrive.rect), scale: scale)
            MotionView.fade(words, from: 0, to: 1, blur: (4, 0), duration: 0.22, curve: .standard)
        }
        // The agent's words, out with a blur, where they stood.
        for depart in departs {
            let words = motion.add(depart.image, at: local(depart.rect), scale: scale)
            MotionView.fade(words, from: 1, to: 0, blur: (0, 4), duration: 0.15, curve: .easeOut)
        }
        // Keep: the fill fades and the words read as plain text.
        for fill in fills {
            let layer = CALayer()
            layer.frame = local(fill)
            layer.backgroundColor = paint.focusFill.cgColor
            layer.cornerRadius = 4
            motion.root.addSublayer(layer)
            MotionView.fade(layer, from: 1, to: 0, blur: nil, duration: 0.32, curve: .easeOut)
        }
        for bar in bars {
            let layer = CALayer()
            layer.frame = local(bar.rect)
            layer.backgroundColor = bar.color.cgColor
            layer.cornerRadius = min(bar.rect.width, bar.rect.height) / 2
            motion.root.addSublayer(layer)
            MotionView.fade(layer, from: 1, to: 0, blur: nil, duration: 0.3, curve: .easeOut)
        }
        // The light across each paragraph, once: green left to right, red right to left.
        if !still {
            let color = keep ? paint.sweepKeep : paint.sweepBack
            for paragraph in paragraphs {
                let box = CALayer()
                box.frame = local(paragraph)
                box.cornerRadius = 6
                box.masksToBounds = true
                motion.root.addSublayer(box)
                let band = CAGradientLayer()
                band.colors = [color.withAlphaComponent(0).cgColor, color.cgColor, color.withAlphaComponent(0).cgColor]
                band.startPoint = CGPoint(x: 0, y: 0.5)
                band.endPoint = CGPoint(x: 1, y: 0.5)
                let width = paragraph.width, bandWidth = paragraph.width * 0.45
                band.bounds = CGRect(x: 0, y: 0, width: bandWidth, height: paragraph.height)
                // As CSS moves a background 45% wide from -60% to 160% of the room it has.
                let from = -0.6 * (width - bandWidth) + bandWidth / 2, to = 1.6 * (width - bandWidth) + bandWidth / 2
                band.position = CGPoint(x: keep ? to : from, y: paragraph.height / 2)
                band.opacity = 0
                box.addSublayer(band)
                let run = CABasicAnimation(keyPath: "position.x")
                run.fromValue = keep ? from : to
                run.toValue = keep ? to : from
                run.duration = 0.3
                run.timingFunction = Curve.sweep.media
                band.add(run, forKey: "run")
                let fade = CAKeyframeAnimation(keyPath: "opacity")
                fade.values = [1, 1, 0]
                fade.keyTimes = [0, 0.8, 1]
                fade.duration = 0.3
                band.add(fade, forKey: "fade")
            }
        }
        CATransaction.commit()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak motion] in motion?.removeFromSuperview() }
        TextMotion.played += 1
    }

    /// For the checks: how many times the text answered.
    static var played = 0
}

// MARK: Key caps

/// One cap per key, 16 pt high with 4 pt corners and 11 pt text. A key alone is a word:
/// "Return", "Delete", "Esc". The palette uses the same drawing code in `Commands.KeyCaps`.
enum Keycaps {
    static let height: CGFloat = 16

    static func width(_ keys: [String]) -> CGFloat { Commands.capsWidth(keys, height: height) }

    /// Draws them from `x`, centred on `midY`.
    static func draw(_ keys: [String], x: CGFloat, midY: CGFloat, fill: NSColor, ink: NSColor) {
        Commands.drawCaps(keys, x: x, midY: midY, height: height, radius: 4, fill: fill, ink: ink)
    }
}

// MARK: Buttons

/// A button of the panel: its label then its keys. Outlined (Keep All), outlined on the page's
/// colour (Keep), quiet: grey text, no outline (Put Back). Pressed, it scales to 0.96 over 150 ms.
final class PanelButton: NSView {
    enum Look { case outlined, keep, quiet }
    let title: String
    let keys: [String]
    let look: Look
    var action: (() -> Void)?
    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }
    private var pressed = false
    private var scale: CGFloat = 1
    private let ticker = Ticker()

    static let height: CGFloat = 24
    private var font: NSFont { .systemFont(ofSize: 12, weight: look == .quiet ? .regular : .medium) }

    init(_ title: String, keys: [String], look: Look) {
        self.title = title
        self.keys = keys
        self.look = look
        super.init(frame: .zero)
        setFrameSize(NSSize(width: idealWidth, height: Self.height))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    var idealWidth: CGFloat {
        10 + ceil(NSAttributedString(string: title, attributes: [.font: font]).size().width) + 8 + Keycaps.width(keys) + 6
    }

    override func draw(_ dirtyRect: NSRect) {
        let paint = Paint(self)
        let context = NSGraphicsContext.current?.cgContext
        context?.saveGState()
        if scale != 1 {
            context?.translateBy(x: bounds.midX, y: bounds.midY)
            context?.scaleBy(x: scale, y: scale)
            context?.translateBy(x: -bounds.midX, y: -bounds.midY)
        }
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        if look == .keep {
            // A shadow of 1 pt under it, then the page's colour.
            NSColor(white: 0, alpha: 0.04).setFill()
            NSBezierPath(roundedRect: bounds.offsetBy(dx: 0, dy: 1).insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6).fill()
            paint.page.setFill()
            shape.fill()
        }
        if pressed { paint.pressed.setFill(); shape.fill() } else if hovered { paint.hover.setFill(); shape.fill() }
        if look != .quiet {
            paint.border.setStroke()
            shape.lineWidth = 1
            shape.stroke()
        }
        let color = look == .quiet && !hovered ? paint.supporting : paint.ink
        let label = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: color])
        let size = label.size()
        label.draw(at: NSPoint(x: 10, y: (bounds.midY - size.height / 2).rounded()))
        Keycaps.draw(keys, x: 10 + ceil(size.width) + 8, midY: bounds.midY, fill: paint.keyBg, ink: paint.supporting)
        context?.restoreGState()
    }

    private func animateScale(to target: CGFloat) {
        let start = scale, began = CACurrentMediaTime()
        guard !still else { scale = target; return needsDisplay = true }
        ticker.run(on: self) { [weak self] in
            guard let self else { return false }
            let t = min(1, CGFloat((CACurrentMediaTime() - began) / 0.15))
            self.scale = start + (target - start) * Curve.easeOut(t)
            self.needsDisplay = true
            return t < 1
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

    override func mouseDown(with event: NSEvent) {
        (enclosingPanel)?.takeKeys()
        pressed = true
        animateScale(to: 0.96)
        // Held until the button comes up.
        guard let window else { return }
        var inside = true
        while let next = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            inside = bounds.contains(convert(next.locationInWindow, from: nil))
            if next.type == .leftMouseUp { break }
        }
        pressed = false
        animateScale(to: 1)
        if inside { action?() }
    }

    override func accessibilityPerformPress() -> Bool { action?(); return true }

    private var enclosingPanel: ReviewPanel? {
        var view = superview
        while let current = view, !(current is ReviewPanel) { view = current.superview }
        return view as? ReviewPanel
    }
}

/// The ✕ at the top right: grey, its tooltip "Close" with an Esc cap under it on hover.
final class CloseButton: NSView {
    var action: (() -> Void)?
    private var hovered = false {
        didSet {
            guard hovered != oldValue else { return }
            needsDisplay = true
            showTip(hovered)
        }
    }
    private var tip: TipView?

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Close")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        let paint = Paint(self)
        if hovered {
            paint.hover.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        let mark = NSAttributedString(string: "\u{2715}", attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: hovered ? paint.ink : paint.grey])
        let size = mark.size()
        mark.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
    }

    private func showTip(_ show: Bool) {
        tip?.removeFromSuperview()
        tip = nil
        guard show, let panel = superview?.superview?.superview as? ReviewPanel ?? enclosingPanel else { return }
        let made = TipView(text: "Close", key: "Esc")
        let corner = convert(NSPoint(x: bounds.maxX, y: bounds.maxY + 6), to: panel)
        made.frame.origin = NSPoint(x: corner.x - made.frame.width, y: corner.y)
        panel.addSubview(made)
        tip = made
    }

    private var enclosingPanel: ReviewPanel? {
        var view = superview
        while let current = view, !(current is ReviewPanel) { view = current.superview }
        return view as? ReviewPanel
    }

    /// For the checks: the tooltip shows.
    var tipShown: Bool { tip != nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func viewWillMove(toWindow newWindow: NSWindow?) { if newWindow == nil { hovered = false } }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { hovered = false; action?() }
    }
    override func accessibilityPerformPress() -> Bool { action?(); return true }
}

/// A tooltip with a key cap: on the ink, in the page's colour.
final class TipView: NSView {
    private let text: String
    private let key: String
    private static let font = NSFont.systemFont(ofSize: 11, weight: .medium)

    init(text: String, key: String) {
        self.text = text
        self.key = key
        super.init(frame: .zero)
        let width = 6 + ceil(NSAttributedString(string: text, attributes: [.font: Self.font]).size().width) + 6 + Keycaps.width([key]) + 3
        setFrameSize(NSSize(width: width, height: 20))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let paint = Paint(self)
        paint.ink.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
        let label = NSAttributedString(string: text, attributes: [.font: Self.font, .foregroundColor: paint.page])
        let size = label.size()
        label.draw(at: NSPoint(x: 6, y: (bounds.midY - size.height / 2).rounded()))
        Keycaps.draw([key], x: 6 + ceil(size.width) + 6, midY: bounds.midY, fill: paint.page.withAlphaComponent(0.18), ink: paint.page.withAlphaComponent(0.8))
    }
}

/// The panel's top row: "Review Edits", Keep All with its keys, ✕.
final class PanelHeader: NSView {
    static let height: CGFloat = 40
    let keepAll = PanelButton("Keep All", keys: ["\u{2325}", "\u{2318}", "Y"], look: .outlined)
    let close = CloseButton()

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(keepAll)
        addSubview(close)
        close.toolTip = nil
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        close.frame.origin = NSPoint(x: bounds.width - 8 - 24, y: (bounds.height - 24) / 2)
        keepAll.frame.origin = NSPoint(x: close.frame.minX - 6 - keepAll.frame.width, y: (bounds.height - PanelButton.height) / 2)
    }

    override func draw(_ dirtyRect: NSRect) {
        let paint = Paint(self)
        let title = NSAttributedString(string: "Review Edits", attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: paint.ink])
        let size = title.size()
        title.draw(at: NSPoint(x: 16, y: (bounds.midY - size.height / 2).rounded()))
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    override func mouseDown(with event: NSEvent) { (superview?.superview as? ReviewPanel)?.takeKeys() }
}

// MARK: The diff

/// The lines of one block, laid out for the panel's width.
final class DiffBlockView: NSView {
    let block: ChangeMarks.DiffBlock
    /// Its place in the panel's blocks.
    var index = 0
    var selected = false { didSet { if selected != oldValue { selectionChanged() } } }
    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }
    let putBack = PanelButton("Put Back", keys: ["Delete"], look: .quiet)
    let keep = PanelButton("Keep", keys: ["Return"], look: .keep)
    weak var panel: ReviewPanel?

    /// One line, laid out: its text and the words to tint.
    private struct Laid {
        let storage: NSTextStorage
        let layout: NSLayoutManager
        let container: NSTextContainer
        let removed: Bool
        let font: NSFont
        let number: Int?
        let height: CGFloat
        let words: [NSRange]
    }
    private var lines: [Laid] = []

    /// The columns of a line: its number, its sign, its text.
    static let numberWidth: CGFloat = 34, signWidth: CGFloat = 14, textLeft: CGFloat = 34 + 14 + 2
    static let rowHeight: CGFloat = 18
    static let actions: CGFloat = 8 + PanelButton.height + 2

    override var isFlipped: Bool { true }

    init(block: ChangeMarks.DiffBlock, width: CGFloat) {
        self.block = block
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 20))
        let font = Theme.font(size: 12.5, mono: 12)
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = Self.rowHeight
        style.maximumLineHeight = Self.rowHeight
        style.lineBreakMode = .byWordWrapping
        let textWidth = max(40, width - Self.textLeft - 12)
        var first = true
        func lay(_ line: ChangeMarks.DiffLine, removed: Bool) -> Laid {
            let storage = NSTextStorage(string: line.text, attributes: [.font: font, .paragraphStyle: style,
                                                                        .baselineOffset: (Self.rowHeight - font.ascender + font.descender) / 2])
            let layout = NSLayoutManager()
            let container = NSTextContainer(size: NSSize(width: textWidth, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            storage.addLayoutManager(layout)
            layout.ensureLayout(for: container)
            let rows = max(Self.rowHeight, layout.usedRect(for: container).height)
            defer { first = false }
            return Laid(storage: storage, layout: layout, container: container, removed: removed, font: font, number: first ? block.line : nil,
                        height: rows + 2, words: line.words.filter { NSMaxRange($0) <= storage.length })
        }
        lines = block.old.map { lay($0, removed: true) } + block.new.map { lay($0, removed: false) }
        addSubview(putBack)
        addSubview(keep)
        putBack.action = { [weak self] in self?.press(keep: false) }
        keep.action = { [weak self] in self?.press(keep: true) }
        selectionChanged()
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Line \(block.line)")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func press(keep: Bool) {
        guard let panel, panel.shown.indices.contains(index), panel.shown[index].same(as: block) else { return }
        if panel.selected != index { panel.select(index) }
        panel.act(keep: keep)
    }

    var linesHeight: CGFloat { lines.reduce(0) { $0 + $1.height } }
    var height: CGFloat { linesHeight + (selected ? Self.actions : 0) }

    private func selectionChanged() {
        putBack.isHidden = !selected
        keep.isHidden = !selected
        putBack.isHidden = putBack.isHidden || panel?.editor?.textView.isEditable == false
        setFrameSize(NSSize(width: frame.width, height: height))
        let y = linesHeight + 8
        keep.frame.origin = NSPoint(x: bounds.width - keep.frame.width, y: y)
        putBack.frame.origin = NSPoint(x: keep.frame.minX - 6 - putBack.frame.width, y: y)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let paint = Paint(self)
        let full = selected || hovered
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: bounds.width, height: linesHeight), xRadius: 5, yRadius: 5).addClip()
        var y: CGFloat = 0
        let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        for line in lines {
            let row = NSRect(x: 0, y: y, width: bounds.width, height: line.height)
            (line.removed ? (full ? paint.delBg : paint.delBgDim) : (full ? paint.addBg : paint.addBgDim)).setFill()
            row.fill()
            if let number = line.number {
                let label = NSAttributedString(string: "\(number)", attributes: [.font: numberFont, .foregroundColor: selected ? paint.grey : paint.faint])
                let size = label.size()
                label.draw(at: NSPoint(x: Self.numberWidth - 6 - size.width, y: y + (20 - size.height) / 2))
            }
            let font = line.font
            let sign = NSAttributedString(string: line.removed ? "\u{2212}" : "+", attributes: [.font: font, .foregroundColor: line.removed ? paint.red : paint.green])
            let signSize = sign.size()
            sign.draw(at: NSPoint(x: Self.numberWidth + (Self.signWidth - signSize.width) / 2, y: y + (20 - signSize.height) / 2))
            let origin = NSPoint(x: Self.textLeft, y: y + 1)
            // The changed words, a little darker, on the height of the letters.
            (line.removed ? paint.delWord : paint.addWord).setFill()
            let tall = ceil(font.ascender - font.descender)
            let units = line.storage.string as NSString
            for word in line.words {
                let glyphs = line.layout.glyphRange(forCharacterRange: word, actualCharacterRange: nil)
                // One fill per row the word is on, to its last letter: not to the row's end where it wraps.
                line.layout.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, fragment, _ in
                    var characters = line.layout.characterRange(forGlyphRange: NSIntersectionRange(glyphs, fragment), actualGlyphRange: nil)
                    while characters.length > 0, [32, 9].contains(units.character(at: NSMaxRange(characters) - 1)) { characters.length -= 1 }
                    while characters.length > 0, [32, 9].contains(units.character(at: characters.location)) { characters.location += 1; characters.length -= 1 }
                    guard characters.length > 0 else { return }
                    let bounds = line.layout.boundingRect(forGlyphRange: line.layout.glyphRange(forCharacterRange: characters, actualCharacterRange: nil),
                                                          in: line.container)
                    let box = NSRect(x: bounds.minX + origin.x, y: rect.minY + origin.y + (rect.height - tall) / 2, width: bounds.width, height: tall)
                    NSBezierPath(roundedRect: box, xRadius: 2, yRadius: 2).fill()
                }
            }
            if line.storage.length > 0, line.storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor != paint.ink {
                line.storage.addAttribute(.foregroundColor, value: paint.ink, range: NSRange(location: 0, length: line.storage.length))
            }
            line.layout.drawGlyphs(forGlyphRange: line.layout.glyphRange(for: line.container), at: origin)
            y += line.height
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    /// A click selects it and gives the panel the keys.
    override func mouseDown(with event: NSEvent) {
        guard let panel, panel.shown.indices.contains(index), panel.shown[index].same(as: block) else { return }
        panel.takeKeys()
        panel.select(index)
    }
}

/// The heading of a section of blocks: once, over them.
final class DiffHeadingView: NSView {
    let title: String
    static let height: CGFloat = 17 + 6

    init(title: String, width: CGFloat) {
        self.title = title
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: Self.height))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: Paint(self).ink2,
                                                       .paragraphStyle: style])
            .draw(with: NSRect(x: 4, y: 0, width: bounds.width - 8, height: 17), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    override func mouseDown(with event: NSEvent) { (enclosingScrollView?.superview?.superview as? ReviewPanel)?.takeKeys() }
}

/// The scrolled part of the panel: sections, each a heading and its blocks, apart by space only.
final class DiffListView: NSView {
    weak var panel: ReviewPanel?
    private enum Item {
        case heading(DiffHeadingView, first: Bool)
        case block(DiffBlockView, index: Int)
    }
    private var items: [Item] = []
    /// Room still held where blocks just left, before item `at`, closing.
    private var gap: (at: Int, height: CGFloat)?
    private var gapStart: CGFloat = 0
    private var gapBegan: CFTimeInterval = 0
    private let ticker = Ticker()

    static let side: CGFloat = 14
    static let bottom: CGFloat = 24
    static let between: CGFloat = 8

    override var isFlipped: Bool { true }

    private var width: CGFloat { ReviewPanel.width - 2 * Self.side }

    /// For the checks: the view of each block shown, in order.
    var blockViews: [DiffBlockView] { items.compactMap { if case .block(let view, _) = $0 { return view } else { return nil } } }
    var headingTitles: [String] { items.compactMap { if case .heading(let view, _) = $0 { return view.title } else { return nil } } }

    /// Made again from the panel's blocks.
    func rebuild(gap: (at: Int, height: CGFloat)? = nil) {
        subviews.filter { !($0 is MotionView) }.forEach { $0.removeFromSuperview() }
        items = []
        guard let panel else { return }
        var heading: String?? = .none
        for (index, block) in panel.shown.enumerated() {
            if heading == .none || heading! != block.heading {
                if let title = block.heading {
                    let view = DiffHeadingView(title: title, width: width)
                    addSubview(view)
                    items.append(.heading(view, first: items.isEmpty))
                } else if !items.isEmpty {
                    // A section with no heading still starts apart.
                    let view = DiffHeadingView(title: "", width: width)
                    view.frame.size.height = 0
                    addSubview(view)
                    items.append(.heading(view, first: false))
                }
                heading = .some(block.heading)
            }
            let view = DiffBlockView(block: block, width: width)
            view.panel = panel
            view.index = index
            view.selected = index == panel.selected
            addSubview(view)
            items.append(.block(view, index: index))
        }
        if let gap {
            self.gap = gap
            gapStart = gap.height
        }
        relayout()
    }

    /// The selection moved: only the two blocks change.
    func selectionChanged() {
        guard let panel else { return }
        for case .block(let view, let index) in items { view.selected = index == panel.selected }
        relayout()
    }

    /// Where each item goes, the room that is closing included.
    func relayout() {
        var y: CGFloat = 0
        for (number, item) in items.enumerated() {
            if let gap, gap.at == number { y += gap.height }
            switch item {
            case .heading(let view, let first):
                y += first ? 4 : 14
                let height = view.title.isEmpty ? 0 : DiffHeadingView.height
                view.frame = NSRect(x: Self.side, y: y, width: width, height: height)
                y += height
            case .block(let view, _):
                if number == 0 { y += 4 }
                view.frame = NSRect(x: Self.side, y: y, width: width, height: view.height)
                y += view.height + Self.between
            }
        }
        if let gap, gap.at >= items.count { y += gap.height }
        let height = max(y + Self.bottom, enclosingScrollView?.contentSize.height ?? 0)
        if frame.size != NSSize(width: ReviewPanel.width, height: height) { setFrameSize(NSSize(width: ReviewPanel.width, height: height)) }
    }

    func scrollToSelected() {
        guard let panel else { return }
        for case .block(let view, let index) in items where index == panel.selected {
            scrollToVisible(view.frame.insetBy(dx: 0, dy: -4))
        }
    }

    /// The block `index`, and its heading when it is the last of its section, leave: a picture of
    /// them fades with a blur where they are, 150 ms, while their room closes in 200 ms. What
    /// stays is where to put the room in the list made again, and its height.
    func leave(_ index: Int) -> (at: Int, height: CGFloat)? {
        guard let number = items.firstIndex(where: { if case .block(_, index) = $0 { return true } else { return false } }),
              case .block(let view, _) = items[number] else { return nil }
        // Not selected any more: the next block takes the selection at the press.
        view.selected = false
        relayout()
        var top = view.frame.minY, bottom = view.frame.maxY + Self.between
        var first = number
        let alone = number > 0 && { if case .heading = items[number - 1] { return true } else { return false } }()
            && (number + 1 >= items.count || { if case .heading = items[number + 1] { return true } else { return false } }())
        if alone, case .heading(let heading, let isFirst) = items[number - 1] {
            first = number - 1
            top = heading.frame.minY - (isFirst ? 4 : 14)
            // The first section going: the next takes the top's 4 pt, not its 14.
            if isFirst, number + 1 < items.count { bottom += 14 - 4 }
        } else if number == 0 {
            top -= 4
        }
        let shot = NSRect(x: 0, y: top, width: bounds.width, height: bottom - top)
        let picture = MotionView.picture(of: self, in: shot)
        let ghost = MotionView(frame: shot)
        let layer = ghost.add(picture, at: ghost.bounds, scale: window?.backingScaleFactor ?? 2)
        addSubview(ghost)
        MotionView.fade(layer, from: 1, to: 0, blur: (0, 4), duration: 0.15, curve: .easeOut)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak ghost] in ghost?.removeFromSuperview() }
        // In the list made again, the items before stay: the room goes where these were.
        let before = items[..<first].count
        return (before, bottom - top)
    }

    /// The room where blocks left closes in 200 ms; at once under Reduce Motion.
    func closeGap() {
        guard gap != nil else { return }
        gapBegan = CACurrentMediaTime()
        guard !still else { gap = nil; return relayout() }
        ticker.run(on: self) { [weak self] in
            guard let self, self.gap != nil else { return false }
            let t = min(1, CGFloat((CACurrentMediaTime() - self.gapBegan) / 0.2))
            self.gap?.height = self.gapStart * (1 - Curve.standard(t))
            if t >= 1 { self.gap = nil }
            self.relayout()
            return t < 1
        }
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    override func mouseDown(with event: NSEvent) { panel?.takeKeys() }
}

// MARK: The window's content

/// The window's content: the text, and the review panel on its right while it is open. The panel
/// widens in 300 ms; closing, its content fades in 120 ms while it narrows to nothing in 240 ms.
/// The text column re-centres in the room left. Reduce Motion: no width animation, fades only.
final class EditorContent: NSView {
    let editor: NSView
    private(set) var panel: ReviewPanel?
    /// The panel's width now, while it opens or closes.
    private(set) var panelWidth: CGFloat = 0
    private let ticker = Ticker()

    /// The thin line under the title row in a theme, over the text that scrolls under it.
    let titleLine = NSBox()
    var onAppearanceChange: (() -> Void)?

    init(editor: NSView) {
        self.editor = editor
        super.init(frame: editor.frame)
        addSubview(editor)
        titleLine.boxType = .custom
        titleLine.borderWidth = 0
        titleLine.fillColor = Theme.line
        titleLine.isHidden = true
        addSubview(titleLine)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        place()
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) { place() }

    private func place() {
        let width = panel == nil ? 0 : min(panelWidth, max(0, bounds.width - 40))
        let editorFrame = NSRect(x: 0, y: 0, width: bounds.width - width, height: bounds.height)
        if editor.frame != editorFrame { editor.frame = editorFrame }
        panel?.frame = NSRect(x: bounds.width - width, y: 0, width: width, height: bounds.height)
        titleLine.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 1)
    }

    /// Opens the panel: the text keeps the line at its top.
    func open(_ panel: ReviewPanel) {
        self.panel?.removeFromSuperview()
        self.panel = panel
        addSubview(panel, positioned: .below, relativeTo: titleLine)
        animate(to: ReviewPanel.width, duration: 0.3, fade: (0, 1, 0.15))
    }

    /// Closes it; `done` once it is gone.
    func close(animated: Bool, done: @escaping () -> Void) {
        guard let panel else { return done() }
        let finish = { [weak self, weak panel] in
            panel?.removeFromSuperview()
            if self?.panel === panel { self?.panel = nil; self?.panelWidth = 0; self?.place() }
            done()
        }
        guard animated, window != nil else { ticker.stop(); return finish() }
        animate(to: 0, duration: 0.24, fade: (1, 0, 0.12), done: finish)
    }

    private func animate(to target: CGFloat, duration: CFTimeInterval, fade: (from: CGFloat, to: CGFloat, duration: CFTimeInterval),
                         done: (() -> Void)? = nil) {
        guard let panel else { return }
        let marks = (editor as? PlainEditorView)?.changeMarks
        let small = ((editor as? PlainEditorView)?.textView.textStorage?.length ?? 0) <= 100_000
        let top = marks?.topOfWindow()
        let start = panelWidth, began = CACurrentMediaTime()
        let instant = still || window == nil
        ticker.run(on: self) { [weak self, weak panel] in
            guard let self, let panel else { return false }
            let elapsed = CACurrentMediaTime() - began
            let t = instant ? 1 : min(1, CGFloat(elapsed / duration))
            let f = min(1, CGFloat(elapsed / fade.duration))
            self.panelWidth = start + (target - start) * Curve.standard(t)
            panel.content.alphaValue = fade.from + (fade.to - fade.from) * Curve.easeOut(window == nil ? 1 : f)
            self.place()
            panel.needsDisplay = true
            let finished = t >= 1 && f >= 1
            // The line at the top stays there while the column moves: each frame for a text of a
            // usual size, once at the end for a long one.
            if let top, small || finished { marks?.scroll(top: top) }
            if finished { done?() }
            return !finished
        }
    }
}
