import AppKit
import PlainKit

/// One window per document. All of them sit as tabs of one window: Plain's own tabs, see Tabs.swift.
final class EditorWindowController: NSWindowController, NSWindowDelegate {
    /// What the window's size and place are saved under. Nothing in a check run, unless a check gives a name.
    static var frameName = Checks.running ? nil : "PlainWindow"

    let editor: PlainEditorView
    var textView: EditorTextView { editor.textView }

    init(content: TextContent) {
        let window = TabWindow(contentRect: NSRect(origin: .zero, size: Theme.defaultWindowSize),
                               styleMask: [.titled, .closable, .miniaturizable, .resizable],
                               backing: .buffered, defer: true)
        // The window takes its size, then the text goes in it: laid out, and its tables lined up, once.
        Self.size(window)
        editor = PlainEditorView(content: content, frame: NSRect(x: 0, y: 0, width: window.contentLayoutRect.width,
                                                                 height: Theme.defaultWindowSize.height))
        // Not the system's tabs: Plain draws its own in the title bar. No full screen: a tab is a
        // window of its own, and another tab could not come to the front in a full-screen space.
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.fullScreenNone)
        window.isRestorable = false
        // No zoom or fade: each tab is a window, and switching, closing or opening one orders windows
        // in and out, which would otherwise animate.
        window.animationBehavior = .none
        window.minSize = NSSize(width: 320, height: 200)
        window.initialFirstResponder = editor.textView
        super.init(window: window)
        shouldCascadeWindows = false
        window.delegate = self
        let help = Shortcuts.titlebarButton(target: self, action: #selector(showShortcuts(_:)))
        window.addTitlebarAccessoryViewController(help)
        helpButton = help.view.subviews.first
        // Send to Agent in the ⌘K palette, first: no button in the title bar.
        editor.agentCommand = { [weak self] in (self?.document as? Document)?.agentCommand }
        // A ⌘-click on a link, or ⌘Return: Plain opens it, from the folder of this tab's file.
        editor.onLinkClick = { [weak self] destination in
            LinkOpener.open(destination, from: (self?.document as? NSDocument)?.fileURL)
        }
        // The pictures and drawings of the text, from the folder of this tab's file, and what opens each.
        editor.onEmbed = { [weak self] destination in
            self?.diagramFiles.file(destination, from: (self?.document as? NSDocument)?.fileURL) ?? .missing
        }
        // A picture, a movie or a drawing asked for in the text: its file goes beside this tab's. See AddMedia.swift.
        editor.onAddMedia = { [weak self] request, place in
            guard let document = self?.document as? Document else { return place.drop() }
            document.addMedia(request, at: place)
        }
        editor.onEmbedOpenTitle = { [weak self] destination in
            LinkOpener.openTitle(destination, from: (self?.document as? NSDocument)?.fileURL)
        }
        let content = EditorContent(editor: editor)
        window.contentView = content
        content.onAppearanceChange = { [weak self] in self?.paintTitleRow() }
        // The title is drawn by Plain, left of the title bar, on the line of the window's buttons: the
        // file's name, then what changed. No toolbar: the title bar keeps the system's height for a
        // titled window. With several tabs, the row of tabs takes the title's place, each tab one
        // line, what changed at its right end.
        window.titleVisibility = .hidden
        let title = NSTitlebarAccessoryViewController()
        title.view = tabStrip
        title.layoutAttribute = .leading
        window.addTitlebarAccessoryViewController(title)
        tabStrip.controller = self
        paintTitleRow()
        titleView.onCounts = { [weak self] in self?.toggleReviewPanel() }
        titleView.onConflicts = { [weak self] in self?.editor.nextConflict(nil) }
        // The counts sliding in: the row of tabs draws each frame too.
        titleView.onSlide = { [weak self] in self?.tabStrip.needsDisplay = true; Tabs.group(of: self?.window)?.changed() }
        // What changed since the user last saw the file: after the name, in the title, and in the
        // review panel while it is open, which shows them as they are now.
        editor.onChangesChange = { [weak self] in
            self?.reviewPanel?.changesChanged()
            self?.showChanges()
        }
        // Review Edits in the ⌘K palette, while there is something to review, then Plain's place in Rex.
        editor.hostCommands = { [weak self] in
            guard let self else { return [] }
            var commands: [HostCommand] = []
            if self.editor.changeCount > 0 || self.reviewPanel != nil {
                commands.append(HostCommand(title: Self.reviewTitle, keys: Commands.keys("r", [.command, .option]), aliases: ["diff", "changes", "edits"]) { [weak self] in
                    self?.toggleReviewPanel()
                })
            }
            // Never the first row, which ⌘K and Return run: only under Send to Agent.
            if (self.document as? Document)?.canSendToAgent == true, let title = AppDelegate.rexTitle {
                commands.append(HostCommand(title: title, keys: "", aliases: ["rex", "plugin", "terminal"]) { AppDelegate.changeRex() })
            }
            commands.append(HostCommand(title: SettingsWindow.command, keys: Commands.keys(",", [.command]), aliases: ["preferences", "options"],
                                        underView: true) { SettingsWindow.show() })
            return commands
        }
        // Keep on the card of one change: that change is seen from now on.
        editor.onKeep = { [weak self] baseline in (self?.document as? Document)?.noteKept(baseline) }
        // Conflicts with a write on disk: their count on the same line.
        editor.onConflictsChange = { [weak self] in
            (self?.document as? Document)?.conflictsChanged()
            self?.showChanges()
        }
    }

    /// The Excalidraw files the text shows. See DiagramFiles.swift.
    private lazy var diagramFiles = DiagramFiles { [weak self] in self?.editor.diagramsChanged() }

    /// The title: the file's name, then the writer's logo with the lines added and removed
    /// since the user last saw it, the conflicts, or that the file changed on disk and could not be
    /// merged into the unsaved edits.
    let titleView = ChangesTitle()
    /// The row of tabs in the title bar, holding the title while there is one tab. See Tabs.swift.
    private(set) lazy var tabStrip = TabStrip(title: titleView)

    /// The title row in a theme: on the page's colour, a thin line under it. In Plain it is the system's.
    private func paintTitleRow() {
        guard let window else { return }
        let side = Theme.side(for: window.effectiveAppearance)
        content?.titleLine.isHidden = side == nil
        // Plain's own is left as AppKit makes it, unless a theme was there before.
        guard side != nil || window.titlebarAppearsTransparent else { return }
        window.titlebarAppearsTransparent = side != nil
        window.backgroundColor = side.map { NSColor($0.page) } ?? .windowBackgroundColor
        (helpButton as? NSButton)?.contentTintColor = side.map { NSColor($0.muted) } ?? .secondaryLabelColor
    }

    /// Another theme: each view takes its colours again, as when light turns to dark.
    func themeChanged() {
        guard let window else { return }
        paintTitleRow()
        func takeColours(_ view: NSView) {
            view.viewDidChangeEffectiveAppearance()
            view.needsDisplay = true
            view.subviews.forEach(takeColours)
        }
        for root in [window.contentView, tabStrip] + (window.childWindows ?? []).map(\.contentView) { root.map(takeColours) }
    }

    /// The tabs of the window, their names or counts changed.
    func tabsChanged() {
        tabStrip.refresh()
        layoutStrip()
    }

    /// With one tab the row fits the title. With several it takes the title bar's
    /// width, from after the window's buttons to well before the "?": AppKit puts a trailing
    /// accessory that has no room on a row of its own, under the others.
    func layoutStrip() {
        guard let window else { return }
        // Only the width: AppKit makes the accessory as tall as the title bar.
        let x = tabStrip.window == nil ? 88 : tabStrip.convert(NSPoint.zero, to: nil).x
        let help = helpButton?.superview?.frame.width ?? 34
        let width = window.frame.width - x - help - 56
        let room = max(200, width)
        // One tab: the title, its name cut to leave its counts in view.
        titleView.maxWidth = max(80, width)
        var size = NSSize(width: ceil(titleView.frame.width), height: tabStrip.frame.height)
        if tabStrip.showsTabs { size.width = room }
        if tabStrip.frame.size != size { tabStrip.setFrameSize(size) }
    }

    func windowDidResize(_ notification: Notification) { layoutStrip() }

    private var isClosing = false

    /// Another tab or another app comes to the front. Not while the window closes: the close saved
    /// already, or the user chose not to.
    func windowDidResignMain(_ notification: Notification) {
        if !isClosing { (document as? Document)?.saveOnLeaving() }
    }

    func windowWillClose(_ notification: Notification) {
        isClosing = true
        closeReviewPanel(animated: false)
        if let window = window as? TabWindow { Tabs.group(of: window)?.remove(window) }
    }

    func showChanges() {
        let document = document as? Document
        let lines = editor.changedLines
        titleView.show(changes: editor.changeCount, added: lines.added, removed: lines.removed,
                       conflicts: document?.conflicts.count ?? 0, notMerged: document?.notMerged == true,
                       writer: document?.writerAgent, working: document?.agentWork?.agent)
        editor.changesWriter = document?.writerAgent.map { $0 == "codex" ? "Codex" : "Claude" }
        if let group = Tabs.group(of: window), group.windows.count > 1 { group.changed() } else { tabsChanged() }
    }

    /// Where the counts are, in the window: on the tab in front when there are several, else in the title.
    var countsInWindow: NSRect? {
        if tabStrip.showsTabs { return tabStrip.frontCountsRect.map { tabStrip.convert($0, to: nil) } }
        guard titleView.window != nil else { return nil }
        return titleView.countsRect.map { titleView.convert($0, to: nil) }
    }

    // MARK: Review Edits

    static let reviewTitle = "Review Edits"

    /// The review panel on the right, while it is open. See ReviewPanel.swift.
    private(set) var reviewPanel: ReviewPanel?
    private var content: EditorContent? { window?.contentView as? EditorContent }

    /// Edit > Review Edits, ⌥⌘R, the palette's row and a click on the counts: opens the panel, or
    /// closes it when it is open.
    @objc func reviewEdits(_ sender: Any?) { toggleReviewPanel() }

    func toggleReviewPanel() {
        if reviewPanel != nil { return closeReviewPanel() }
        let marks = editor.changeMarks
        marks.computeNow()
        guard editor.changeCount > 0, let content else { return }
        // The bar under the text gives way to the panel: the change in focus becomes its selection.
        let focused = marks.focusIndex.map { marks.hunks[$0].block }
        marks.close()
        let panel = ReviewPanel(editor: editor)
        panel.onClose = { [weak self] in self?.closeReviewPanel() }
        panel.onKeepAll = { [weak self] in (self?.document as? Document)?.keepAll() }
        reviewPanel = panel
        panel.reload()
        if let focused, let index = panel.shown.firstIndex(where: { $0.block == focused }) { panel.select(index, reveal: false) }
        // ⌥⌘G and a click on a change's bar select its block in the panel.
        marks.onPanelFocus = { [weak self] block in
            guard let panel = self?.reviewPanel, let index = panel.shown.firstIndex(where: { $0.block == block }) else { return }
            panel.select(index)
            panel.list.scrollToSelected()
            panel.takeKeys()
        }
        content.open(panel)
        titleView.pressed = true
        tabStrip.needsDisplay = true
        window?.makeFirstResponder(panel)
    }

    func closeReviewPanel(animated: Bool = true) {
        guard let panel = reviewPanel else { return }
        reviewPanel = nil
        let marks = editor.changeMarks
        marks.onPanelFocus = nil
        marks.panelBlock = nil
        titleView.pressed = false
        tabStrip.needsDisplay = true
        if window?.firstResponder === panel || window?.firstResponder?.isKind(of: NSView.self) == true
            && (window?.firstResponder as? NSView)?.isDescendant(of: panel) == true {
            window?.makeFirstResponder(editor.textView)
        }
        content?.close(animated: animated) {}
    }

    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(reviewEdits(_:)) { return reviewPanel != nil || editor.changeCount > 0 }
        return true
    }

    /// The "?" at the right of the title bar.
    private(set) var helpButton: NSView?

    @objc func showShortcuts(_ sender: Any?) { Shortcuts.toggle(from: helpButton) }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// NSDocument calls this whenever the tab's file is set or changes (a save as, a move, a
    /// rename): `@` then lists the files near the new place and links from its folder.
    override func synchronizeWindowTitleWithDocumentName() {
        super.synchronizeWindowTitleWithDocumentName()
        let url = (document as? NSDocument)?.fileURL
        if url != editor.documentURL { diagramFiles.forget() }
        editor.documentURL = url
        titleView.name = window?.title ?? ""
        Tabs.group(of: window)?.changed()
    }

    /// The size and place of the window it will be a tab of, or those of the last window.
    private static func size(_ window: NSWindow) {
        if let front = Tabs.host?.selected { return window.setFrame(front.frame, display: false) }
        if let frameName, window.setFrameUsingName(frameName) { return }
        var size = Theme.defaultWindowSize
        if let visible = NSScreen.main?.visibleFrame {
            size.height = min(size.height, visible.height)
            size.width = min(size.width, visible.width)
        }
        window.setContentSize(size)
        window.center()
    }

    /// Every file opens as a tab of the one window, at the end of its row.
    func joinTabs() {
        guard let window = window as? TabWindow else { return }
        Tabs.join(window)
        window.makeFirstResponder(editor.textView)
    }

    // MARK: Keeping one's place across a reload

    /// Where the reader is: the source line at the top of the window and how far it is scrolled
    /// past the top of that line, and the line and column of the caret.
    struct Place {
        var topLine: Int
        var offset: CGFloat
        var caretLine: Int
        var caretColumn: Int
    }

    private func line(of index: Int, in text: NSString) -> (line: Int, start: Int) {
        var line = 0, start = 0, position = 0
        let limit = min(index, text.length)
        while position < limit {
            let range = text.lineRange(for: NSRange(location: position, length: 0))
            let next = NSMaxRange(range)
            if next > limit || next == position { break }
            line += 1
            start = next
            position = next
        }
        return (line, start)
    }

    private func start(ofLine wanted: Int, in text: NSString) -> Int {
        var line = 0, position = 0
        while line < wanted && position < text.length {
            let next = NSMaxRange(text.lineRange(for: NSRange(location: position, length: 0)))
            if next == position { break }
            position = next
            line += 1
        }
        return min(position, text.length)
    }

    func place() -> Place {
        let view = editor.textView
        let text = view.string as NSString
        let caret = line(of: view.selectedRange().location, in: text)
        // In the coordinates of the text: 0 is the top of the first line, the margin above it is negative.
        // Converted from the scroll view's: on macOS 26.6 the text view does not always start at its top.
        let clip = editor.contentView
        let layout = editor.layoutManager
        // A line above the window whose layout was dropped (the caret left a line that showed its
        // markers) is only estimated, and the scroll position follows the estimate. The first question
        // about the layout lays that line out again and moves both, so the top would be read a line or
        // two off. Everything from the start to the window's bottom is laid out first, then read.
        if text.length > 0 {
            let estimate = view.convert(clip.bounds.origin, from: clip).y - view.textContainerOrigin.y
            layout.ensureLayout(forBoundingRect: NSRect(x: 0, y: 0, width: editor.container.size.width,
                                                        height: max(estimate, 0) + clip.bounds.height),
                                in: editor.container)
        }
        let y = view.convert(clip.bounds.origin, from: clip).y - view.textContainerOrigin.y
        var place = Place(topLine: 0, offset: y, caretLine: caret.line,
                          caretColumn: view.selectedRange().location - caret.start)
        guard text.length > 0, y > 0 else { return place }
        let glyph = layout.glyphIndex(for: NSPoint(x: 0, y: y), in: editor.container)
        let top = line(of: layout.characterIndexForGlyph(at: glyph), in: text)
        let fragment = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: top.start), effectiveRange: nil)
        place.topLine = top.line
        place.offset = y - fragment.minY
        return place
    }

    /// Puts the same line back at the top of the window, and the caret on its line, or the given
    /// selection. The selection is set first: what it reveals changes the layout the scroll is
    /// worked out from.
    func restore(_ place: Place, selection: [NSValue]? = nil) {
        let view = editor.textView
        let text = view.string as NSString
        if let selection {
            view.selectedRanges = selection.map { value in
                let range = value.rangeValue
                let start = min(range.location, text.length)
                return NSValue(range: NSRange(location: start, length: min(range.length, text.length - start)))
            }
        } else {
            let caretStart = start(ofLine: place.caretLine, in: text)
            var contentsEnd = 0
            text.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: caretStart, length: 0))
            view.setSelectedRange(NSRange(location: min(caretStart + place.caretColumn, contentsEnd), length: 0))
        }

        var lineTop: CGFloat = 0
        var offset = place.offset
        if text.length > 0 {
            let top = min(start(ofLine: place.topLine, in: text), text.length - 1)
            let layout = editor.layoutManager
            let line = text.lineRange(for: NSRange(location: top, length: 0))
            // Everything above, and the line itself, must be laid out for the position to be exact.
            layout.ensureLayout(forCharacterRange: NSRange(location: 0, length: NSMaxRange(line)))
            let glyphs = layout.glyphRange(forCharacterRange: line, actualCharacterRange: nil)
            let firstRow = layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            let lastRow = glyphs.length > 0
                ? layout.lineFragmentRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil) : firstRow
            lineTop = firstRow.minY
            // The line may take fewer rows than it did. The window then starts on its last row,
            // not on the lines after it.
            if offset >= lastRow.maxY - firstRow.minY { offset = lastRow.minY - firstRow.minY }
            view.sizeToFit()
        }
        let clip = editor.contentView
        let top = view.convert(NSPoint(x: 0, y: lineTop + offset + view.textContainerOrigin.y), to: clip)
        let wanted = NSRect(origin: NSPoint(x: 0, y: top.y), size: clip.bounds.size)
        clip.scroll(to: clip.constrainBoundsRect(wanted).origin)
        editor.reflectScrolledClipView(clip)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // A backstop for the watcher: look at the file whenever the tab comes to the front.
        (document as? Document)?.fileMayHaveChanged()
    }

    private func rememberFrame() {
        if let name = Self.frameName { window?.saveFrame(usingName: name) }
    }

    /// Typing is undone through the document, which is how it knows it has unsaved edits.
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        (document as? NSDocument)?.undoManager
    }

    func windowDidEndLiveResize(_ notification: Notification) { rememberFrame() }
    func windowDidMove(_ notification: Notification) { rememberFrame() }
}
