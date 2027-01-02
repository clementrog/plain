import AppKit
import PlainKit

/// Plain's own tabs. macOS keeps its tab bar on a row of its own under the title, one line per tab,
/// and will not hide it while a window has two tabs, so Plain does not use the system's tabs. Each
/// file has its own window. The windows of one group share a frame, and only the
/// tab in front is on screen: the others are ordered out, as the system does with its own tabs.
/// Every way a window is put on screen goes through `TabWindow.order(_:relativeTo:)`, so ordering a
/// tab's window to the front, by Plain or by AppKit (a file opened again, a sheet, the Window menu),
/// selects that tab.
@MainActor
final class Tabs {
    private(set) static var groups: [Tabs] = []

    private(set) var windows: [TabWindow] = []
    /// The tab in front, the one window of the group on screen.
    private(set) weak var selected: TabWindow?

    static func group(of window: NSWindow?) -> Tabs? { (window as? TabWindow)?.tabs }

    /// The tabs of a window, in their order: the window alone when it is not one of Plain's.
    static func windows(of window: NSWindow?) -> [NSWindow] {
        guard let window else { return [] }
        return group(of: window)?.windows ?? [window]
    }

    /// The group a new tab goes in: that of the window in front, or the first on screen.
    static var host: Tabs? {
        let shown = groups.filter { group in group.selected.map { $0.isVisible || $0.isMiniaturized } == true }
        return shown.first { $0.windows.contains { $0 === NSApp.mainWindow } } ?? shown.first
    }

    /// A new tab goes at the end of its group. With none on screen, the window starts a group of its own.
    static func join(_ window: TabWindow) {
        guard let host, let front = host.selected else {
            let group = Tabs()
            groups.append(group)
            group.insert(window, at: 0)
            return
        }
        window.setFrame(front.frame, display: false)
        host.insert(window, at: host.windows.count)
    }

    private func insert(_ window: TabWindow, at index: Int) {
        Self.group(of: window)?.remove(window)
        windows.insert(window, at: min(max(index, 0), windows.count))
        window.tabs = self
        if selected == nil { selected = window }
        changed()
    }

    /// The tab leaves the group: closed, or taken to another window. When it was in front, the tab
    /// after it comes to the front, or the one before it when it was the last.
    func remove(_ window: TabWindow) {
        guard let index = windows.firstIndex(of: window) else { return }
        if selected === window, windows.count > 1, window.isVisible {
            let next = windows[index + 1 < windows.count ? index + 1 : index - 1]
            next.makeKeyAndOrderFront(nil)
        }
        windows.remove(at: index)
        window.tabs = nil
        if selected === window || selected == nil { selected = windows.first }
        if windows.isEmpty { Self.groups.removeAll { $0 === self } }
        if windows.count < 2 { release() }
        changed()
    }

    // MARK: Widths held

    /// The width every tab keeps while the pointer stays in the row after a tab's × closed one, so the
    /// next tab's × comes under the pointer, as in Safari and Chrome. Nil the rest of the time.
    private(set) var heldWidth: CGFloat?
    private var holdMonitor: Any?

    func hold(width: CGFloat) {
        heldWidth = width
        guard holdMonitor == nil else { return }
        // The pointer anywhere in a window of Plain but the row of the tab in front: the hold ends.
        holdMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .rightMouseDown, .scrollWheel]) { [weak self] event in
            guard let self else { return event }
            let strip = (self.selected?.windowController as? EditorWindowController)?.tabStrip
            if event.window !== self.selected || strip.map({ !$0.contains(windowPoint: event.locationInWindow) }) ?? true { self.release() }
            return event
        }
    }

    /// The pointer left the row: the tabs take their own widths again.
    func release() {
        if let holdMonitor { NSEvent.removeMonitor(holdMonitor) }
        holdMonitor = nil
        guard heldWidth != nil else { return }
        heldWidth = nil
        changed()
    }

    /// Brings the tab to the front, with the keyboard.
    func select(_ window: TabWindow) {
        guard windows.contains(window) else { return }
        window.makeKeyAndOrderFront(nil)
    }

    /// Puts the tab at that place in the row.
    func move(_ window: TabWindow, to index: Int) {
        guard let from = windows.firstIndex(of: window) else { return }
        let to = min(max(index, 0), windows.count - 1)
        guard from != to else { return }
        windows.remove(at: from)
        windows.insert(window, at: to)
        changed()
    }

    /// The tab, dragged out of its row: a window of its own, at that frame.
    func takeOut(_ window: TabWindow, frame: NSRect) {
        guard windows.count > 1, windows.contains(window) else { return }
        remove(window)
        let group = Tabs()
        Self.groups.append(group)
        group.insert(window, at: 0)
        window.setFrame(frame, display: false)
        window.makeKeyAndOrderFront(nil)
    }

    /// The window's tab, dropped on this row: it joins it at that place, in front, at this group's frame.
    func bring(_ window: TabWindow, at index: Int) {
        guard let front = selected, front !== window else { return }
        if windows.contains(window) { return move(window, to: index) }
        let frame = front.frame
        let wasShown = window.isVisible
        Self.group(of: window)?.remove(window)
        if wasShown { window.orderOut(nil) }
        window.setFrame(frame, display: false)
        insert(window, at: index)
        window.makeKeyAndOrderFront(nil)
    }

    // MARK: Showing one tab

    /// Before the window goes on screen: it is the tab in front now, at the frame of the one it replaces.
    fileprivate func willShow(_ window: TabWindow) {
        guard windows.contains(window), selected !== window else { return }
        if let old = selected, old.frame != window.frame { window.setFrame(old.frame, display: false) }
        selected = window
    }

    /// After: every other tab of the group leaves the screen.
    fileprivate func didShow(_ window: TabWindow) {
        guard selected === window else { return }
        for other in windows where other !== window && other.isVisible { other.orderOut(nil) }
        for other in windows { other.isExcludedFromWindowsMenu = other !== window }
        changed()
    }

    /// The tabs, their titles or counts changed: the row of every window of the group draws again.
    func changed() {
        for window in windows { (window.windowController as? EditorWindowController)?.tabsChanged() }
    }
}

/// The window of one tab. See `Tabs`.
final class TabWindow: NSWindow {
    fileprivate(set) var tabs: Tabs?

    override func order(_ place: NSWindow.OrderingMode, relativeTo other: Int) {
        guard place != .out, let tabs else { return super.order(place, relativeTo: other) }
        tabs.willShow(self)
        super.order(place, relativeTo: other)
        tabs.didShow(self)
    }

    override func orderFrontRegardless() {
        tabs?.willShow(self)
        super.orderFrontRegardless()
        tabs?.didShow(self)
    }
}

/// The row of tabs, in the title bar right of the window's buttons, while the window has more than
/// one: each tab one line, its file's name, and at its right end the writer's logo with "+4 −2".
/// The tab in front is filled, its name bright and semibold; the others have no fill, a grey name
/// and faded counts. Under the pointer a tab gets a faint fill and a ×, in the place of its counts;
/// the tab in front keeps its counts, which open its list of changes, and its × comes right of them.
/// "+" after the last tab opens a new one. With one tab the row shows the title, on the same line.
///
/// Too many tabs for the width: they shrink down to `minimumWidth`, then the row scrolls sideways
/// (trackpad, or the wheel), the "+" staying at its right end, and the tab in front kept in view.
final class TabStrip: NSView {
    /// A tab's height: it fits the system's title bar, about 28 points, on the line of its buttons.
    static let height: CGFloat = 24
    static let minimumWidth: CGFloat = 104
    static let gap: CGFloat = 2
    static let plusSize: CGFloat = 22
    /// Where the first tab starts, measured from the window's left edge.
    static let firstTabX: CGFloat = 90

    /// The title of the one tab: shown alone while the window has one.
    let title: ChangesTitle
    weak var controller: EditorWindowController?

    private var hovered: Int?
    private var hoveredClose = false
    private var hoveredPlus = false
    private var offset: CGFloat = 0
    /// The logo and the light of each tab whose agent is at work. See AgentWork.swift.
    private let working = WorkingOverlay(frame: .zero)
    /// The tab being dragged in the row, and how far from its place.
    private var dragging: (window: TabWindow, dx: CGFloat)?

    override var isFlipped: Bool { true }

    init(title: ChangesTitle) {
        self.title = title
        super.init(frame: NSRect(x: 0, y: 0, width: title.frame.width, height: ChangesTitle.height))
        addSubview(title)
        addSubview(working)
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel("Tabs")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private var group: Tabs? { Tabs.group(of: window) }
    /// The tabs to draw: more than one, or none, and then the title shows.
    var tabs: [TabWindow] { (group?.windows.count ?? 0) > 1 ? group!.windows : [] }
    var showsTabs: Bool { !tabs.isEmpty }

    func refresh() {
        title.isHidden = showsTabs
        if !showsTabs {
            hovered = nil
            dragging = nil
            // The title shows the agent at work now; the row's own layers go with the row.
            working.show([:], dark: dark)
        }
        // A tab in front after a × closed the one before: its tab under the pointer shows its ×.
        if group?.heldWidth != nil, let window, window.isVisible { hover(at: convert(window.mouseLocationOutsideOfEventStream, from: nil)) }
        keepSelectedInView()
        placeTitle()
        needsDisplay = true
    }

    /// Whether that point of the window is in the row.
    func contains(windowPoint point: NSPoint) -> Bool { bounds.contains(convert(point, from: nil)) }

    /// The one tab's title, on the line of the window's buttons.
    private func placeTitle() {
        let y = (round(buttonsMiddle - ChangesTitle.height / 2))
        if title.frame.origin != NSPoint(x: 0, y: y) { title.setFrameOrigin(NSPoint(x: 0, y: y)) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        placeTitle()
    }

    // MARK: Layout

    /// From the strip's left edge to where the first tab starts.
    private var inset: CGFloat {
        guard window != nil else { return 12 }
        let x = convert(NSPoint.zero, to: nil).x
        return max(0, min(Self.firstTabX - x, 40))
    }

    /// The tabs line up with the vertical centre of the window buttons.
    private var buttonsMiddle: CGFloat {
        guard let button = window?.standardWindowButton(.closeButton), button.window != nil else { return bounds.midY }
        let middle = convert(button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil), from: nil).y
        return min(max(middle, Self.height / 2), bounds.height - Self.height / 2)
    }

    /// The width each tab gets, and the room the row has for them.
    private var layout: (width: CGFloat, area: NSRect) {
        let count = CGFloat(tabs.count)
        let area = NSRect(x: inset, y: buttonsMiddle - Self.height / 2,
                          width: max(0, bounds.width - inset - Self.gap - Self.plusSize - 4), height: Self.height)
        if let held = group?.heldWidth { return (held, area) }
        let share = floor((area.width - Self.gap * (count - 1)) / max(count, 1))
        // The tabs share the whole row, down to their least width; past that it scrolls.
        return (max(Self.minimumWidth, share), area)
    }

    private var contentWidth: CGFloat {
        let (width, _) = layout
        let count = CGFloat(tabs.count)
        return count * width + max(0, count - 1) * Self.gap
    }

    /// Where each tab is in the strip, scrolled, the one dragged following the pointer.
    func rect(ofTab index: Int) -> NSRect {
        let (width, area) = layout
        var x = area.minX + CGFloat(index) * (width + Self.gap) - offset
        if let dragging, tabs.indices.contains(index), tabs[index] === dragging.window { x += dragging.dx }
        return NSRect(x: x, y: area.minY, width: width, height: Self.height)
    }

    var plusRect: NSRect {
        let (_, area) = layout
        let x = min(area.minX + contentWidth - offset, area.maxX) + Self.gap
        return NSRect(x: x, y: area.midY - Self.plusSize / 2, width: Self.plusSize, height: Self.plusSize)
    }

    func closeRect(ofTab index: Int) -> NSRect {
        let tab = rect(ofTab: index)
        return NSRect(x: tab.maxX - 5 - 16, y: tab.midY - 8, width: 16, height: 16)
    }

    private func keepSelectedInView() {
        let (_, area) = layout
        let maximum = max(0, contentWidth - area.width)
        if let index = tabs.firstIndex(where: { $0 === group?.selected }) {
            let (width, _) = layout
            let x = CGFloat(index) * (width + Self.gap)
            if x - offset < 0 { offset = x }
            if x + width - offset > area.width { offset = x + width - area.width }
        }
        offset = min(max(offset, 0), maximum)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        // AppKit makes a title bar accessory as tall as the title bar.
        placeTitle()
        keepSelectedInView()
    }

    // MARK: What a tab shows

    private func info(_ window: TabWindow) -> ChangesTitle? {
        (window.windowController as? EditorWindowController)?.titleView
    }

    /// What sits at a tab's right end: its parts (a string, or a writer's logo, and where), where the
    /// counts and the conflicts are, and where it all starts.
    private typealias Line = (items: [(NSAttributedString?, String?, NSRect)], counts: NSRect?, conflicts: NSRect?, minX: CGFloat)

    /// "Not merged", or the logo and counts, then the number of conflicts on amber, ending at `maxX`,
    /// on the tab's middle. Nil with none of these. A narrow tab shows less, by `level`: 1 without the
    /// logo; 2 the logo alone (a green dot when Plain does not know the writer), still the counts to
    /// click, and the conflicts; 3 without the conflicts.
    private func trailing(of title: ChangesTitle, endingAt maxX: CGFloat, midY: CGFloat, faded: Bool, level: Int = 0) -> Line? {
        let colors = ChangesTitle.colors(dark: dark)
        let alpha: CGFloat = faded ? 0.7 : 1
        func small(_ text: String, _ color: NSColor) -> NSAttributedString {
            NSAttributedString(string: text, attributes: [.font: ChangesTitle.digits, .foregroundColor: color.withAlphaComponent(color.alphaComponent * alpha)])
        }
        // Laid out from 0, then moved to end at maxX.
        var items: [(NSAttributedString?, String?, NSRect)] = []
        var x: CGFloat = 0
        var counts: NSRect?, conflicts: NSRect?
        func place(_ string: NSAttributedString) -> NSRect {
            let size = string.size()
            defer { x += ceil(size.width) }
            return NSRect(x: x, y: midY - size.height / 2, width: size.width, height: size.height)
        }
        if title.notMerged {
            if level == 0 {
                let words = small("Not merged", Theme.secondary)
                items.append((words, nil, place(words)))
            }
        } else if let agent = title.working {
            // An agent at work: its logo alone, at every level, the only sign the wait is on. With
            // changes still to review it is their click target, as the logo alone is when room is short.
            items.append((nil, agent, NSRect(x: x, y: midY - 6, width: 12, height: 12)))
            x += 12
            if title.changes > 0 { counts = NSRect(x: -5, y: midY - 8, width: x + 10, height: 16) }
        } else if title.changes > 0 {
            let logoOnly = level >= 2
            if let writer = logoOnly ? title.writer ?? "" : title.writer, level == 0 || logoOnly {
                items.append((nil, writer, NSRect(x: x, y: midY - 6, width: 12, height: 12)))
                x += 12
            }
            if !logoOnly {
                if !items.isEmpty { x += 5 }
                let plus = small("+\(title.added)", colors.green)
                items.append((plus, nil, place(plus)))
            }
            if level <= 1 {
                x += 5
                let minus = small("\u{2212}\(title.removed)", colors.red)
                items.append((minus, nil, place(minus)))
            }
            counts = NSRect(x: -5, y: midY - 8, width: x + 10, height: 16)
        }
        if title.conflicts > 0, level <= 2 {
            // Short, for the width of a tab: the number, on amber. The title with one tab says it in words.
            if !items.isEmpty { x += 5 + 6 }
            let number = small("\(title.conflicts)", Theme.pick(dark: dark, .white, .black) { $0.page })
            x += 5
            let rect = place(number)
            items.append((number, nil, rect))
            conflicts = NSRect(x: rect.minX - 5, y: midY - 8, width: ceil(rect.width) + 10, height: 16)
        }
        guard !items.isEmpty else { return nil }
        var box = items.reduce(NSRect.null) { $0.union($1.2) }
        if let counts { box = box.union(counts) }
        if let conflicts { box = box.union(conflicts) }
        let dx = maxX - box.maxX
        return (items.map { ($0.0, $0.1, $0.2.offsetBy(dx: dx, dy: 0)) }, counts?.offsetBy(dx: dx, dy: 0),
                conflicts?.offsetBy(dx: dx, dy: 0), box.minX + dx)
    }

    /// The right end of a tab. Behind, it ends where the × does, which takes its place under the
    /// pointer. The tab in front keeps its counts, to be clicked, and its × comes right of them.
    private func line(ofTab index: Int) -> Line? {
        guard tabs.indices.contains(index), let title = info(tabs[index]) else { return nil }
        let rect = rect(ofTab: index)
        let front = tabs[index] === group?.selected
        // In front, or with an agent at work: the × comes right of the end, which never gives way to it.
        let end = front || title.working != nil ? closeRect(ofTab: index).minX - 2 : closeRect(ofTab: index).maxX
        // The name keeps room to be read: what does not fit beside it is left out, never drawn over it.
        for level in 0...3 {
            guard let line = trailing(of: title, endingAt: end, midY: rect.midY, faded: !front, level: level) else { return nil }
            if line.minX - 4 - (rect.minX + 11) >= Self.nameRoom { return line }
        }
        return nil
    }

    /// The least width a tab's name keeps beside its right end.
    static let nameRoom: CGFloat = 32

    /// Where the counts of the tab in front are, in this view: the list of changes opens under them.
    var frontCountsRect: NSRect? { frontLine?.counts }
    var frontConflictsRect: NSRect? { frontLine?.conflicts }

    private var frontLine: Line? {
        guard showsTabs, let index = tabs.firstIndex(where: { $0 === group?.selected }) else { return nil }
        return line(ofTab: index)
    }

    /// For the checks: where a tab's counts are drawn, nil while its × is in their place.
    func countsShown(ofTab index: Int) -> NSRect? {
        guard tabs.indices.contains(index), !hidesEnd(index) else { return nil }
        return line(ofTab: index)?.counts
    }

    /// For the checks: where a tab's logo is, drawn or moving, nil with none or while its × has its place.
    func logoShown(ofTab index: Int) -> NSRect? {
        guard tabs.indices.contains(index), !hidesEnd(index) else { return nil }
        return line(ofTab: index)?.items.first { $0.1 != nil }?.2
    }

    /// For the checks: how many tabs show an agent at work, moving.
    var workingShown: Int { working.shown }

    /// A back tab under the pointer shows its × in the place of its end, unless an agent is at work on it.
    private func hidesEnd(_ index: Int) -> Bool {
        hovered == index && dragging == nil && tabs[index] !== group?.selected && info(tabs[index])?.working == nil
    }

    /// The name of the tab in front: a double-click there renames the file.
    var frontNameRect: NSRect? {
        guard showsTabs, let index = tabs.firstIndex(where: { $0 === group?.selected }) else { return nil }
        return nameRect(ofTab: index)
    }

    /// The name, on the tab's middle whatever its right end shows, up to that end or the ×: it never
    /// moves, and is cut the same with the pointer on the tab or not.
    func nameRect(ofTab index: Int) -> NSRect {
        let rect = rect(ofTab: index)
        let end = min(closeRect(ofTab: index).minX, line(ofTab: index)?.minX ?? .infinity)
        return NSRect(x: rect.minX + 6, y: rect.midY - 8, width: max(0, end - 4 - rect.minX - 6), height: 16)
    }

    // MARK: Drawing

    private var dark: Bool { effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }

    override func draw(_ dirtyRect: NSRect) {
        guard showsTabs else { return }
        let dark = self.dark
        let (_, area) = layout
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: NSRect(x: area.minX - 1, y: 0, width: area.width + 2, height: bounds.height)).setClip()
        let order = tabs.indices.sorted { a, b in (tabs[a] === dragging?.window ? 1 : 0) < (tabs[b] === dragging?.window ? 1 : 0) }
        for index in order where rect(ofTab: index).insetBy(dx: -1, dy: -1).intersects(dirtyRect) { drawTab(index, dark: dark) }
        NSGraphicsContext.restoreGraphicsState()
        placeWorking()
        // The "+".
        let plus = plusRect
        if hoveredPlus {
            Theme.pick(dark: dark, NSColor(white: 0, alpha: 0.043), NSColor(white: 1, alpha: 0.04)) { $0.hover }.setFill()
            NSBezierPath(roundedRect: plus, xRadius: 6, yRadius: 6).fill()
        }
        let cross = NSBezierPath()
        cross.move(to: NSPoint(x: plus.midX, y: plus.midY - 4.5)); cross.line(to: NSPoint(x: plus.midX, y: plus.midY + 4.5))
        cross.move(to: NSPoint(x: plus.midX - 4.5, y: plus.midY)); cross.line(to: NSPoint(x: plus.midX + 4.5, y: plus.midY))
        cross.lineWidth = 1.4
        cross.lineCapStyle = .round
        Theme.pick(dark: dark, NSColor(srgbRed: 0.525, green: 0.525, blue: 0.545, alpha: 1),
                   NSColor(srgbRed: 0.553, green: 0.557, blue: 0.576, alpha: 1)) { $0.muted }.setStroke()
        cross.stroke()
    }

    /// The moving logo and light of each tab an agent is at work on, clipped to the row, left of "+".
    private func placeWorking() {
        guard showsTabs else { return working.show([:], dark: dark) }
        let (_, area) = layout
        let clip = NSRect(x: area.minX - 1, y: 0, width: area.width + 2, height: bounds.height)
        if working.frame != clip { working.frame = clip }
        var items: [ObjectIdentifier: WorkingOverlay.Item] = [:]
        for index in tabs.indices {
            guard let title = info(tabs[index]), let agent = title.working,
                  let logo = line(ofTab: index)?.items.first(where: { $0.1 != nil })?.2 else { continue }
            let (name, box) = nameText(index)
            let shift = NSPoint(x: -clip.minX, y: -clip.minY)
            items[ObjectIdentifier(tabs[index])] = WorkingOverlay.Item(
                agent: agent, logo: logo.offsetBy(dx: shift.x, dy: shift.y), nameRect: box.offsetBy(dx: shift.x, dy: shift.y),
                nameKey: name.string + (tabs[index] === group?.selected ? "|front" : "")) { bounds in
                    name.draw(with: bounds, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
                }
        }
        working.show(items, dark: dark)
    }

    /// A tab's name as drawn, and where.
    private func nameText(_ index: Int) -> (NSAttributedString, NSRect) {
        let window = tabs[index]
        let front = window === group?.selected
        let ink: NSColor = front
            ? Theme.pick(dark: dark, NSColor(srgbRed: 0.114, green: 0.114, blue: 0.122, alpha: 1),
                         NSColor(srgbRed: 0.91, green: 0.91, blue: 0.918, alpha: 1)) { $0.text }
            : Theme.pick(dark: dark, NSColor(srgbRed: 0.431, green: 0.431, blue: 0.451, alpha: 1),
                         NSColor(srgbRed: 0.604, green: 0.608, blue: 0.627, alpha: 1)) { $0.muted }
        let truncating = NSMutableParagraphStyle()
        truncating.lineBreakMode = .byTruncatingMiddle
        let name = NSAttributedString(string: info(window)?.name ?? "", attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: front ? .semibold : .medium), .foregroundColor: ink, .paragraphStyle: truncating,
        ])
        var box = nameRect(ofTab: index)
        box.origin.x += 5
        box.size.width -= 5
        return (name, box)
    }

    private func drawTab(_ index: Int, dark: Bool) {
        let window = tabs[index]
        guard let title = info(window) else { return }
        let rect = rect(ofTab: index)
        let front = window === group?.selected
        let hover = hovered == index && dragging == nil
        let shape = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
        if front {
            let fill = Theme.pick(dark: dark, .white, NSColor(white: 1, alpha: 0.09)) { $0.panel }
            let edge = Theme.pick(dark: dark, NSColor(white: 0, alpha: 0.07), NSColor(white: 1, alpha: 0.05)) { $0.line }
            if dark {
                fill.setFill()
                shape.fill()
                edge.setStroke()
                let ring = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 6.5, yRadius: 6.5)
                ring.lineWidth = 1
                ring.stroke()
            } else {
                NSGraphicsContext.saveGraphicsState()
                let shadow = NSShadow()
                shadow.shadowColor = NSColor(white: 0, alpha: 0.06)
                shadow.shadowBlurRadius = 2
                shadow.shadowOffset = NSSize(width: 0, height: -1)
                shadow.set()
                fill.setFill()
                shape.fill()
                NSGraphicsContext.restoreGraphicsState()
                edge.setStroke()
                let ring = NSBezierPath(roundedRect: rect.insetBy(dx: -0.5, dy: -0.5), xRadius: 7.5, yRadius: 7.5)
                ring.lineWidth = 1
                ring.stroke()
            }
        } else if hover || dragging?.window === window {
            Theme.pick(dark: dark, NSColor(white: 0, alpha: 0.043), NSColor(white: 1, alpha: 0.04)) { $0.hover }.setFill()
            shape.fill()
        }
        // The right end: behind, the × takes its place under the pointer.
        let rightEnd = hidesEnd(index) ? nil : line(ofTab: index)
        // The pressed counts of the tab in front while its list of changes is open.
        if front, title.pressed, let counts = rightEnd?.counts {
            Theme.pick(dark: dark, NSColor(white: 0, alpha: 0.07), NSColor(white: 1, alpha: 0.10)) { $0.code }.setFill()
            NSBezierPath(roundedRect: counts, xRadius: 5, yRadius: 5).fill()
        }
        if let conflicts = rightEnd?.conflicts {
            ChangesTitle.colors(dark: dark).amber.withAlphaComponent(front ? 1 : 0.7).setFill()
            NSBezierPath(roundedRect: conflicts, xRadius: 8, yRadius: 8).fill()
        }
        // The name.
        let (name, nameBox) = nameText(index)
        name.draw(with: nameBox, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        // The logo and counts, the conflicts. While an agent works the overlay holds the logo, moving;
        // counts coming in slide from 6 pt to the right, fading in.
        let into = title.countsIn
        for (string, writer, place) in rightEnd?.items ?? [] {
            if let writer {
                if title.working != nil { continue }
                NSGraphicsContext.saveGraphicsState()
                if !front { NSGraphicsContext.current?.cgContext.setAlpha(0.7) }
                if writer.isEmpty {
                    ChangesTitle.colors(dark: dark).green.setFill()
                    NSBezierPath(ovalIn: place.insetBy(dx: 3, dy: 3)).fill()
                } else {
                    ChangesTitle.drawLogo(writer, in: place, dark: dark)
                }
                NSGraphicsContext.restoreGraphicsState()
            } else if let string {
                let counted = rightEnd?.counts?.contains(NSPoint(x: place.midX, y: place.midY)) == true
                NSGraphicsContext.saveGraphicsState()
                if counted, into < 1 { NSGraphicsContext.current?.cgContext.setAlpha(into) }
                string.draw(at: NSPoint(x: place.minX + (counted ? (1 - into) * 6 : 0), y: place.minY))
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        // The × under the pointer.
        if hover {
            let close = closeRect(ofTab: index)
            if hoveredClose {
                Theme.pick(dark: dark, NSColor(white: 0, alpha: 0.07), NSColor(white: 1, alpha: 0.10)) { $0.code }.setFill()
                NSBezierPath(roundedRect: close, xRadius: 5, yRadius: 5).fill()
            }
            let x = NSBezierPath()
            x.move(to: NSPoint(x: close.midX - 3.5, y: close.midY - 3.5)); x.line(to: NSPoint(x: close.midX + 3.5, y: close.midY + 3.5))
            x.move(to: NSPoint(x: close.midX + 3.5, y: close.midY - 3.5)); x.line(to: NSPoint(x: close.midX - 3.5, y: close.midY + 3.5))
            x.lineWidth = 1.4
            x.lineCapStyle = .round
            Theme.pick(dark: dark, NSColor(srgbRed: 0.525, green: 0.525, blue: 0.545, alpha: 1),
                       NSColor(srgbRed: 0.604, green: 0.608, blue: 0.627, alpha: 1)) { $0.muted }.setStroke()
            x.stroke()
        }
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

    // MARK: The pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    private func tab(at point: NSPoint) -> Int? {
        let (_, area) = layout
        guard area.contains(point) else { return nil }
        return tabs.indices.first { rect(ofTab: $0).contains(point) }
    }

    /// For the checks: the tab under the pointer now.
    func hover(at point: NSPoint?) {
        let index = point.flatMap(tab(at:))
        let close = index.map { closeRect(ofTab: $0).contains(point!) } ?? false
        let plus = point.map { showsTabs && plusRect.contains($0) } ?? false
        guard index != hovered || close != hoveredClose || plus != hoveredPlus else { return }
        (hovered, hoveredClose, hoveredPlus) = (index, close, plus)
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) { hover(at: convert(event.locationInWindow, from: nil)) }
    override func mouseEntered(with event: NSEvent) { hover(at: convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) {
        hover(at: nil)
        if window === group?.selected { group?.release() }
    }

    override func scrollWheel(with event: NSEvent) {
        guard showsTabs else { return super.scrollWheel(with: event) }
        let delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        let (_, area) = layout
        offset = min(max(offset - delta, 0), max(0, contentWidth - area.width))
        needsDisplay = true
    }

    /// The row takes its clicks itself; the window is dragged from its empty part, as from a title bar.
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let window = window as? TabWindow else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard showsTabs else { return dragWindow(window, from: event) }
        hover(at: point)
        if plusRect.contains(point) { return NSDocumentController.shared.newDocument(nil) }
        guard let index = tab(at: point) else {
            if event.clickCount == 2 { return Self.titleBarDoubleClick(window) }
            return window.performDrag(with: event)
        }
        let tab = tabs[index]
        if hovered == index, closeRect(ofTab: index).contains(point) { return close(tab) }
        if tab === group?.selected {
            if let counts = frontCountsRect, counts.insetBy(dx: -2, dy: -2).contains(point) { return controller?.toggleReviewPanel() ?? () }
            if let conflicts = frontConflictsRect, conflicts.insetBy(dx: -2, dy: -2).contains(point) {
                return controller?.editor.nextConflict(nil) ?? ()
            }
        } else {
            group?.select(tab)
        }
        track(tab, from: event)
    }

    /// A tab's ×: an untouched tab closes at once; one with unsaved edits comes to the front first, then
    /// is saved and closes, or asks when it could not be saved.
    private func close(_ tab: TabWindow) {
        group?.hold(width: layout.width)
        guard let document = tab.windowController?.document as? NSDocument else { return tab.close() }
        if document.isDocumentEdited {
            group?.select(tab)
            tab.performClose(nil)
        } else {
            document.close()
        }
    }

    /// What a double-click on an empty part of the title bar does, as the system setting says.
    static func titleBarDoubleClick(_ window: NSWindow) {
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
        case "Minimize": window.performMiniaturize(nil)
        case "None": break
        default: window.performZoom(nil)
        }
    }

    // MARK: Dragging

    /// How far the pointer must go before a press becomes a drag, and how far out of the row a tab
    /// must be pulled to leave it.
    private static let dragStart: CGFloat = 4
    private static let tearOff: CGFloat = 28

    /// A tab pressed: dragged along the row it moves there; pulled out of the row it becomes a window
    /// of its own, which follows the pointer and joins the row it is dropped on, if any. A tab that
    /// was behind came to the front on the press: its own window's row follows the drag.
    func track(_ tab: TabWindow, from down: NSEvent) {
        if tab !== window, let strip = (tab.windowController as? EditorWindowController)?.tabStrip {
            return strip.track(tab, from: down)
        }
        let start = convert(down.locationInWindow, from: nil)
        var base: Int?
        defer { dragging = nil; needsDisplay = true }
        while let event = NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture, inMode: .eventTracking, dequeue: true) {
            if event.type == .leftMouseUp { return }
            let point = convert(event.locationInWindow, from: nil)
            if base == nil, hypot(point.x - start.x, point.y - start.y) < Self.dragStart { continue }
            if base == nil { base = tabs.firstIndex(of: tab) }
            guard let from = base else { return }
            let row = layout.area
            if (point.y < row.minY - Self.tearOff || point.y > row.maxY + Self.tearOff), tabs.count > 1 {
                dragging = nil
                return tearOff(tab)
            }
            slide(tab, from: from, by: point.x - start.x)
        }
    }

    /// The tab follows the pointer along the row, and takes the place of the one whose middle it passes.
    private func slide(_ tab: TabWindow, from: Int, by dx: CGFloat) {
        guard let group else { return }
        let (width, _) = layout
        let step = width + Self.gap
        let x = CGFloat(from) * step + dx
        let wanted = min(max(Int(floor((x + width / 2) / step)), 0), tabs.count - 1)
        if wanted != tabs.firstIndex(of: tab) { group.move(tab, to: wanted) }
        let now = CGFloat(tabs.firstIndex(of: tab) ?? wanted)
        dragging = (tab, x - now * step)
        needsDisplay = true
    }

    /// The tab leaves the row: its own window, under the pointer, follows it until the button is
    /// let go. Dropped on the row of a window of Plain, it joins that row there.
    private func tearOff(_ tab: TabWindow) {
        guard let source = window, let group else { return }
        let frame = source.frame
        let index = tabs.firstIndex(of: tab) ?? 0
        let tabRect = rect(ofTab: index)
        // The new window is placed so the pointer holds it where it held the tab: by its title bar.
        let grabInWindow = convert(NSPoint(x: tabRect.minX + 40, y: tabRect.midY), to: nil)
        let mouse = NSEvent.mouseLocation
        var newFrame = frame
        newFrame.origin = NSPoint(x: mouse.x - grabInWindow.x, y: mouse.y - grabInWindow.y)
        group.takeOut(tab, frame: newFrame)
        Self.follow(tab, grab: grabInWindow)
    }

    /// The one tab of a window, dragged by its title: the window follows the pointer, and joins
    /// the row of the window it is dropped on, if any.
    private func dragWindow(_ window: TabWindow, from down: NSEvent) {
        if down.clickCount == 2 { return Self.titleBarDoubleClick(window) }
        Self.follow(window, grab: down.locationInWindow)
    }

    /// Moves the window with the pointer until the button is let go. On release over the title row
    /// of another window of Plain, the tab joins it.
    private static func follow(_ window: TabWindow, grab: NSPoint) {
        var moved = false
        while let event = NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture, inMode: .eventTracking, dequeue: true) {
            let mouse = NSEvent.mouseLocation
            if event.type == .leftMouseUp { break }
            moved = true
            window.setFrameOrigin(NSPoint(x: mouse.x - grab.x, y: mouse.y - grab.y))
        }
        guard moved else { return }
        let mouse = NSEvent.mouseLocation
        for case let target as TabWindow in NSApp.orderedWindows where target !== window && target.isVisible {
            guard let strip = (target.windowController as? EditorWindowController)?.tabStrip, let group = target.tabs else { continue }
            let rect = strip.window.map { $0.convertToScreen(strip.convert(strip.bounds, to: nil)) } ?? .zero
            guard rect.insetBy(dx: 0, dy: -6).contains(mouse) else { continue }
            let point = strip.convert(target.convertPoint(fromScreen: mouse), from: nil)
            group.bring(window, at: strip.insertionIndex(at: point.x))
            return
        }
    }

    /// Where a tab dropped at that x goes in this row.
    func insertionIndex(at x: CGFloat) -> Int {
        guard showsTabs else { return x < title.frame.midX ? 0 : 1 }
        for index in tabs.indices where x < rect(ofTab: index).midX { return index }
        return tabs.count
    }
}

extension Document {
    /// ⌘Q or a close saves. With edits that could not be saved it asks on the tab's window: a tab behind
    /// comes to the front first, so the question is never asked off screen.
    override func canClose(withDelegate delegate: Any, shouldClose shouldCloseSelector: Selector?,
                           contextInfo: UnsafeMutableRawPointer?) {
        saveOnLeaving()
        if isDocumentEdited, let window = editorController?.window, !window.isVisible, !window.isMiniaturized {
            window.makeKeyAndOrderFront(nil)
        }
        super.canClose(withDelegate: delegate, shouldClose: shouldCloseSelector, contextInfo: contextInfo)
    }
}
