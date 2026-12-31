import AppKit
import PlainKit

/// Plain's own tabs in the title row. Through real clicks: a click on a tab
/// brings it to the front; a back tab shows its counts; the counts of the tab in front open its
/// list of changes; a tab dragged along the row moves there; a tab's × closes it; "+" opens a new
/// tab. Down to one tab, the title shows alone again. Each tab is one line, with the counts at
/// its right end. The × takes their place under the pointer without moving the name. Switching
/// tabs has no window animation. After a ×, the tabs keep their widths while the pointer stays
/// in the row. The keys are in `testTabs`, the double-click on a tab's name in `testRename`.
/// Taking a tab out to its own window and back follows the real
/// pointer, which a posted event does not move: the two steps are called here, not dragged.
extension SelfTest {
    private func strip(_ document: Document) -> TabStrip { document.editorController!.tabStrip }

    private func click(tab index: Int, of document: Document, at place: (NSRect) -> NSPoint = { NSPoint(x: $0.midX, y: $0.minY + 10) }) async {
        let strip = strip(document)
        guard let window = strip.window else { return }
        await click(at: strip.convert(place(strip.rect(ofTab: index)), to: nil), in: window)
    }

    func testTabStrip() async {
        await closeAll()
        let urls = ["one", "two", "three"].map { write("strip/\($0).md", "# \($0)\n\nLine.\n") }
        var docs: [Document] = []
        for url in urls { if let document = await open(url) { docs.append(document) } }
        guard docs.count == 3 else { return check("strip: three files open", false, "\(docs.count)") }
        let windows = docs.compactMap { window($0) }
        guard await keysArrive(in: docs[2], "strip") else { return }

        let front = strip(docs[2])
        let first = front.convert(front.rect(ofTab: 0), to: nil)
        check("strip: three tabs in the title row, the title alone hidden, one window on screen",
              front.showsTabs && front.title.isHidden && tabs(windows[2]).count == 3
                && windows.filter(\.isVisible).count == 1 && windows[2].isVisible,
              "tabs \(tabs(windows[2]).count), visible \(windows.filter(\.isVisible).count)")
        // The tabs share the whole row, "+" at its right end.
        check("strip: the first tab starts right of the window's buttons, 24 pt high, the three tabs sharing the row up to \"+\" at its end",
              abs(first.minX - TabStrip.firstTabX) < 1 && first.height == TabStrip.height
                && front.rect(ofTab: 1).width == first.width && front.bounds.maxX - front.plusRect.maxX <= 4 + 3,
              "\(first), + at \(front.plusRect) in \(front.bounds)")
        // With everything on one line, the title bar is the system's own height,
        // with no toolbar to make it taller, and the tabs sit in it on the line of the window's buttons.
        let barBottom = windows[2].contentLayoutRect.maxY
        let bar = windows[2].frame.height - barBottom
        let buttons = windows[2].standardWindowButton(.closeButton).map { $0.convert($0.bounds, to: nil) } ?? .zero
        check("strip: the title bar is the system's height, the tabs inside it, on the buttons' line",
              windows[2].toolbar == nil && bar <= 32 && first.minY >= barBottom && first.maxY <= windows[2].frame.height
                && abs(first.midY - buttons.midY) < 1.5,
              "bar \(bar), tab \(first), buttons \(buttons)")
        check("strip: the tabs' windows open, close and switch with no animation",
              windows.allSatisfy { $0.animationBehavior == .none }, windows.map { "\($0.animationBehavior.rawValue)" }.joined(separator: " "))
        check("strip: a tab with no changes shows its name on one line, in the middle",
              abs((front.frontNameRect?.midY ?? 0) - front.rect(ofTab: 2).midY) < 1, "\(String(describing: front.frontNameRect))")

        // A click on a tab brings it to the front, with the keys, at the same frame.
        await click(tab: 0, of: docs[2])
        await until(2) { NSApp.keyWindow === windows[0] }
        check("strip: a click on a tab brings it to the front, with the keys",
              frontTab(windows[0]) === windows[0] && NSApp.keyWindow === windows[0] && windows[0].isVisible
                && !windows[2].isVisible && windows[0].frame == windows[2].frame
                && windows[0].firstResponder === textView(docs[0]),
              "front \(String(describing: frontTab(windows[0])?.title)), key \(NSApp.keyWindow?.title ?? "none")")

        // A write by someone else: the back tab shows its counts.
        rewrite(urls[1], "# two\n\nLine changed.\nAnd more.\n", byRename: true)
        let title = docs[1].editorController!.titleView
        await until(4) { title.changes > 0 }
        await drain()
        check("strip: a back tab's write shows on its tab, logo and counts", title.text == "+2 \u{2212}1" && !windows[1].isVisible,
              title.text)
        // Behind, its counts sit at the tab's right end; under the pointer its × takes their place.
        let firstStrip = strip(docs[0])
        let countsBehind = firstStrip.countsShown(ofTab: 1)
        let nameBehind = firstStrip.nameRect(ofTab: 1)
        let behindRect = firstStrip.rect(ofTab: 1)
        firstStrip.hover(at: NSPoint(x: behindRect.midX, y: behindRect.midY))
        check("strip: under the pointer, a back tab's × takes the place of its counts, its name stays",
              countsBehind.map { $0.intersects(firstStrip.closeRect(ofTab: 1)) && $0.maxX <= behindRect.maxX } == true
                && firstStrip.countsShown(ofTab: 1) == nil && firstStrip.nameRect(ofTab: 1) == nameBehind,
              "counts \(String(describing: countsBehind)), × \(firstStrip.closeRect(ofTab: 1))")
        firstStrip.hover(at: nil)
        await press("2", [.command])
        await until(2) { NSApp.keyWindow === windows[1] }
        let second = strip(docs[1])
        if let name = second.frontNameRect, let counts = second.frontCountsRect {
            check("strip: the tab in front has its counts on its name's line, at its right end, its × right of them",
                  abs(counts.midY - name.midY) < 1.5 && name.maxX <= counts.minX && counts.maxX <= second.closeRect(ofTab: 1).minX
                    && counts.maxX > second.rect(ofTab: 1).maxX - 40, "name \(name) counts \(counts)")
        } else {
            check("strip: the tab in front has its counts on its name's line", false, "no counts or name")
        }
        // Shrunk to their least width, the tabs leave their names room, and nothing spills out of a tab.
        let full = windows[1].frame
        windows[1].setFrame(NSRect(origin: full.origin, size: NSSize(width: 420, height: full.height)), display: true)
        await drain()
        let narrow = (0..<3).map { (second.rect(ofTab: $0), second.nameRect(ofTab: $0)) }
        check("strip: in the narrowest tabs, each name keeps room and the counts of the tab in front stay inside it",
              narrow.allSatisfy { $0.0.width == TabStrip.minimumWidth && $0.1.width >= TabStrip.nameRoom }
                && second.frontCountsRect.map { second.rect(ofTab: 1).contains($0) && $0.minX >= narrow[1].1.maxX } == true,
              "\(narrow.map { "\($0.0.width)/\($0.1.width)" }) counts \(String(describing: second.frontCountsRect))")
        // Counts too long for it, from a writer Plain does not know: still something to click for the list.
        title.show(changes: 3, added: 123, removed: 45, conflicts: 0, notMerged: false, writer: nil)
        check("strip: in the narrowest tab, long counts by an unknown writer still leave a target for the list",
              second.frontCountsRect.map { second.rect(ofTab: 1).contains($0) } == true && second.nameRect(ofTab: 1).width >= TabStrip.nameRoom,
              String(describing: second.frontCountsRect))
        docs[1].editorController?.showChanges()
        windows[1].setFrame(full, display: true)
        await drain()
        if let counts = second.frontCountsRect {
            await click(at: second.convert(NSPoint(x: counts.midX, y: counts.midY), to: nil), in: windows[1])
        }
        check("strip: a click on the counts of the tab in front opens its review panel",
              docs[1].editorController?.reviewPanel != nil && title.pressed)
        await press(.escape)
        check("strip: Esc closes the review panel", docs[1].editorController?.reviewPanel == nil)
        await pause(0.35)
        // Keep All: the counts go, the name stays where it was.
        let nameWithCounts = second.frontNameRect
        docs[1].markAsSeen(nil)
        await until(2) { title.text.isEmpty }
        await drain()
        check("strip: the counts gone, the tab's name has not moved",
              title.text.isEmpty && second.frontCountsRect == nil && nameWithCounts != nil
                && second.frontNameRect?.origin == nameWithCounts?.origin,
              "before \(String(describing: nameWithCounts)) after \(String(describing: second.frontNameRect))")

        // Dragged along the row, the tab moves there and stays in front.
        let rect = second.rect(ofTab: 1)
        let start = second.convert(NSPoint(x: rect.midX, y: rect.minY + 10), to: nil)
        postMouse(.leftMouseDown, at: start, in: windows[1])
        for step in 1...8 { postMouse(.leftMouseDragged, at: NSPoint(x: start.x + CGFloat(step) * 30, y: start.y), in: windows[1]) }
        postMouse(.leftMouseUp, at: NSPoint(x: start.x + 240, y: start.y), in: windows[1])
        await drain()
        check("strip: a tab dragged along the row moves there, still in front",
              tabs(windows[1]) == [windows[0], windows[2], windows[1]] && frontTab(windows[1]) === windows[1],
              tabs(windows[1]).map(\.title).joined(separator: ", "))

        // A back tab's × closes it; the tab in front stays. In a window narrow enough that they shrank,
        // the tabs keep their widths while the pointer stays in the row.
        let wide = windows[1].frame
        windows[1].setFrame(NSRect(origin: wide.origin, size: NSSize(width: 560, height: wide.height)), display: true)
        await drain()
        let shrunk = second.rect(ofTab: 0).width
        let closeAt = second.closeRect(ofTab: 0)
        second.hover(at: NSPoint(x: closeAt.midX, y: closeAt.midY))
        await click(at: second.convert(NSPoint(x: closeAt.midX, y: closeAt.midY), to: nil), in: windows[1])
        await until(2) { documents.count == 2 }
        check("strip: a back tab's × closes it, the tab in front stays",
              documents.count == 2 && !documents.contains { $0 === docs[0] } && frontTab(windows[1]) === windows[1]
                && tabs(windows[1]) == [windows[2], windows[1]],
              "documents \(documents.count)")
        check("strip: after a ×, the tabs keep their width while the pointer is in the row: the next × is under it",
              second.rect(ofTab: 0).width == shrunk && second.closeRect(ofTab: 0) == closeAt,
              "\(shrunk) then \(second.rect(ofTab: 0).width)")
        if let content = windows[1].contentView?.frame {
            postMouse(.mouseMoved, at: NSPoint(x: content.midX, y: content.midY), in: windows[1])
            await drain()
        }
        check("strip: once the pointer leaves the row, the tabs take their own width again",
              second.rect(ofTab: 0).width > shrunk, "\(shrunk) then \(second.rect(ofTab: 0).width)")
        windows[1].setFrame(wide, display: true)
        await drain()

        // "+" opens a new tab at the end, in front; ⌘W on it brings back the one before.
        await click(at: second.convert(NSPoint(x: second.plusRect.midX, y: second.plusRect.midY), to: nil), in: windows[1])
        await until(2) { documents.count == 3 }
        let added = documents.first { $0.fileURL == nil }
        check("strip: \"+\" opens a new untitled tab at the end, in front",
              added != nil && tabs(windows[1]).last === added.flatMap { window($0) } && frontTab(windows[1]) === added.flatMap { window($0) },
              tabs(windows[1]).map(\.title).joined(separator: ", "))
        await press("w", [.command])
        await until(2) { documents.count == 2 }
        check("strip: ⌘W on the last tab brings the one before it to the front",
              documents.count == 2 && frontTab(windows[1]) === windows[1] && windows[1].isVisible && NSApp.keyWindow === windows[1])

        // An agent at work on the tab behind: its logo stays at the right end, hovered or not, moving in
        // the overlay, even at the least width; it goes when the turn that holds the handoff ended.
        let row = strip(docs[1])
        docs[2].beginSend().handoff = "/h/strip.md"
        docs[2].showSent("Sent to Claude", agent: "claude", detail: "1 change")
        await drain()
        row.displayIfNeeded()
        let logo = row.logoShown(ofTab: 0)
        row.hover(at: logo.map { NSPoint(x: $0.midX, y: $0.midY) })
        row.displayIfNeeded()
        let hovered = row.logoShown(ofTab: 0)
        check("strip: a tab behind with Claude at work keeps its logo at its right end, hovered or not, the × right of it, moving",
              logo != nil && hovered == logo && row.closeRect(ofTab: 0).minX >= (logo?.maxX ?? .infinity) && row.workingShown == 1,
              "logo \(String(describing: logo)) hovered \(String(describing: hovered)) × \(row.closeRect(ofTab: 0)) moving \(row.workingShown)")
        row.hover(at: nil)
        windows[1].setFrame(NSRect(origin: wide.origin, size: NSSize(width: 300, height: wide.height)), display: true)
        await drain()
        check("strip: at the least width the logo of the tab at work stays, the name keeps its room",
              row.rect(ofTab: 0).width == TabStrip.minimumWidth && row.logoShown(ofTab: 0) != nil
                && row.nameRect(ofTab: 0).width >= TabStrip.nameRoom,
              "\(row.rect(ofTab: 0)) logo \(String(describing: row.logoShown(ofTab: 0))) name \(row.nameRect(ofTab: 0))")
        windows[1].setFrame(wide, display: true)
        await drain()
        docs[2].agentTurnEnded(handoff: "/h/strip.md")
        await drain()
        row.displayIfNeeded()
        check("strip: once the turn ended, no logo and nothing moving", row.logoShown(ofTab: 0) == nil && row.workingShown == 0,
              "logo \(String(describing: row.logoShown(ofTab: 0))) moving \(row.workingShown)")

        // Taken out to a window of its own, and back.
        guard let group = Tabs.group(of: windows[1]), let out = windows[2] as? TabWindow else { return }
        docs[1].beginSend().handoff = "/h/alone.md"
        docs[1].showSent("Sent to Claude", agent: "claude", detail: "1 change")
        await drain()
        group.takeOut(out, frame: windows[1].frame.offsetBy(dx: 40, dy: -40))
        await drain()
        check("strip: down to one tab while Claude works, the title shows it and the row's moving layers are gone",
              strip(docs[1]).workingShown == 0 && strip(docs[1]).title.working == "claude",
              "row \(strip(docs[1]).workingShown) title \(strip(docs[1]).title.working ?? "none")")
        docs[1].agentTurnEnded(handoff: "/h/alone.md")
        await drain()
        check("strip: a tab taken out is a window of its own, and one tab left shows the title alone",
              tabs(out) == [out] && tabs(windows[1]) == [windows[1]] && out.isVisible && windows[1].isVisible
                && !strip(docs[1]).showsTabs && !strip(docs[1]).title.isHidden,
              "\(tabs(out).count) \(tabs(windows[1]).count)")
        Tabs.group(of: windows[1])?.bring(out, at: 0)
        await drain()
        check("strip: brought back, it joins the row at its place, in front, at the window's frame",
              tabs(windows[1]) == [out, windows[1]] && frontTab(windows[1]) === out && !windows[1].isVisible
                && out.frame == windows[1].frame,
              tabs(windows[1]).map(\.title).joined(separator: ", "))

        // Quitting with edits Plain cannot save by itself in a tab behind, its file gone: it comes to the
        // front, where the question is.
        guard let behind = documents.first(where: { $0 === docs[1] }), let url = behind.fileURL else { return }
        unlink(url.path)
        behind.updateChangeCount(.changeDone)
        NSDocumentController.shared.reviewUnsavedDocuments(withAlertTitle: nil, cancellable: true, delegate: nil,
                                                           didReviewAllSelector: nil, contextInfo: nil)
        let question = await sheet(on: behind)
        check("strip: a quit with unsaved edits in a tab behind brings it to the front to ask",
              question != nil && windows[1].isVisible && frontTab(windows[1]) === windows[1] && !out.isVisible,
              "sheet \(question != nil), visible \(windows[1].isVisible)")
        if let question { _ = await clickButton("Cancel", in: question) }
        _ = await sheetGone(on: behind)
        await closeAll()
    }
}
