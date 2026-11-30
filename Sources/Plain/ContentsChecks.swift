import AppKit
import PlainKit

/// A table of contents (`/toc`, `/toc h1-h4`, ⌘K), kept in line with the
/// headings, its links going to them; the contents card; Go to Section in ⌘K. On the text, and on
/// a view with no window.
extension StyleChecks {
    private static func heading(_ level: Int, _ title: String, at start: Int = 0) -> HeadingShape {
        HeadingShape(level: level, lineStart: start, title: title)
    }

    static func contents() {
        // Levels, as typed and as written.
        let specs: [(String, [Int]?)] = [("h1", [1]), ("h1,h2", [1, 2]), ("h1-h4", [1, 2, 3, 4]), ("1-3", [1, 2, 3]),
                                         ("H2\u{2013}H3", [2, 3]), ("h3,h1", [1, 3]), ("h1-", [1]), ("h2,", [2]),
                                         ("h7", nil), ("x", nil), ("h3-h1", nil), ("", nil), ("toc", nil)]
        for (spec, want) in specs {
            record("toc: levels of '\(spec)' are \(want.map { "\($0)" } ?? "none")", Contents.levels(spec) == want,
                   "\(Contents.levels(spec).map { "\($0)" } ?? "none")")
        }
        record("toc: levels written h2-h3, h1, h1,h3 and shown H2–H3, H1, H1, H3",
               Contents.spec([2, 3]) == "h2-h3" && Contents.spec([1]) == "h1" && Contents.spec([1, 3]) == "h1,h3"
                   && Contents.label([2, 3]) == "H2\u{2013}H3" && Contents.label([1]) == "H1" && Contents.label([1, 3]) == "H1, H3", "")
        let split = Contents.splitLevels("toc h1-h4"), bare = Contents.splitLevels("toc"), level = Contents.splitLevels("h1")
        record("toc: 'toc h1-h4' is the name and H1 to H4; 'toc' and 'h1' have no levels",
               split.words == "toc" && split.levels == [1, 2, 3, 4] && bare.levels == nil && level.levels == nil && level.words == "h1",
               "\(split) \(bare) \(level)")

        // GitHub's anchors.
        for (title, want) in [("What the app does", "what-the-app-does"), ("Step 1: read", "step-1-read"), ("C++ & Rust", "c--rust"),
                              ("snake_case-name", "snake_case-name"), ("Écrire l'été !", "écrire-lété-"), ("a [b] \\c", "a-b-c")] {
            record("toc: the anchor of '\(title)' is \(want)", Contents.slug(title) == want, Contents.slug(title))
        }
        let twins = [heading(2, "Notes"), heading(2, "Notes"), heading(2, "Notes 1"), heading(2, "Notes")]
        record("toc: repeated headings get -1, -2, as on GitHub", Contents.anchors(twins) == ["notes", "notes-1", "notes-1-1", "notes-2"],
               "\(Contents.anchors(twins))")
        record("toc: an in-page link finds its heading, case and escapes aside",
               Contents.heading(for: "#Notes-1", in: twins) == twins[1] && Contents.heading(for: "#notes-2", in: twins) == twins[3]
                   && Contents.heading(for: "#%C3%A9crire", in: [heading(1, "Écrire")])?.title == "Écrire"
                   && Contents.heading(for: "#none", in: twins) == nil && Contents.heading(for: "plan.md", in: twins) == nil, "")

        // The levels when none are typed.
        let report = [heading(1, "Title"), heading(2, "A"), heading(3, "B")]
        for (label, headings, want) in [("a title then H2s", report, [2, 3]), ("several H1s", [heading(1, "A"), heading(1, "B"), heading(2, "C")], [1, 2]),
                                        ("a title alone", [heading(1, "T")], [1]), ("no heading", [], [2, 3]),
                                        ("a title then H3s", [heading(1, "T"), heading(3, "C")], [3, 4]),
                                        ("no title", [heading(2, "A"), heading(3, "B")], [2, 3])] {
            record("toc: the default levels for \(label) are \(want)", Contents.defaultLevels(headings) == want,
                   "\(Contents.defaultLevels(headings))")
        }

        // The list: nested by level, never two steps at once, brackets escaped.
        let nested = [heading(2, "a"), heading(4, "b"), heading(3, "c"), heading(2, "d"), heading(5, "e"), heading(3, "x [y]")]
        let lines = Contents.lines(nested, levels: [2, 3, 4])
        record("toc: the list nests by level, one step at a time, other levels left out",
               lines == ["- [a](#a)", "  - [b](#b)", "  - [c](#c)", "- [d](#d)", "  - [x \\[y\\]](#x-y)"], "\(lines)")
        record("toc: the block in a quote, with \\r\\n",
               Contents.block([heading(2, "A")], levels: [2], prefix: "> ", newline: "\r\n") == "> <!-- toc h2 -->\r\n> - [A](#a)", "")
        let escaped = Contents.lines([heading(2, "\\*star\\* a\\b [c] \\[d\\] end\\")], levels: [2])
        record("toc: a heading's escapes stay as they are in its link, other backslashes doubled",
               escaped == ["- [\\*star\\* a\\\\b \\[c\\] \\[d\\] end\\\\](#star-ab-c-d-end)"], "\(escaped)")

        // The marker line is hidden, but on the revealed line; a comment that is not one stays as typed.
        func hidden(_ text: String, _ piece: String) -> Bool {
            let map = Styler.style(text), range = (text as NSString).range(of: piece)
            let want = Style.marker.rawValue | Style.tocMarker.rawValue
            return (range.location..<NSMaxRange(range)).allSatisfy { map.styles[$0] & want == want }
        }
        func shown(_ text: String, _ piece: String) -> Bool {
            let map = Styler.style(text), range = (text as NSString).range(of: piece)
            return (range.location..<NSMaxRange(range)).allSatisfy { map.styles[$0] & Style.tocMarker.rawValue == 0 }
        }
        record("toc: the marker is hidden, the list under it is not",
               hidden("# T\n\n<!-- toc h2-h3 -->\n- [A](#a)\n\n## A\n", "<!-- toc h2-h3 -->")
                   && shown("# T\n\n<!-- toc h2-h3 -->\n- [A](#a)\n\n## A\n", "- [A](#a)"), "")
        record("toc: a bare marker, one in a quote and one in CRLF text are hidden too",
               hidden("<!-- toc -->\n- [A](#a)\n", "<!-- toc -->") && hidden("> <!-- TOC h2 -->\n> - [A](#a)\n", "<!-- TOC h2 -->")
                   && hidden("Text.\r\n\r\n<!-- toc h2 -->\r\n- [A](#a)\r\n", "<!-- toc h2 -->"), "")
        record("toc: a comment that is not a marker, or not alone on its line, or in code, stays as typed",
               shown("<!-- toc h9 -->\n", "<!-- toc h9 -->") && shown("<!-- tocs -->\n", "<!-- tocs -->")
                   && shown("Text <!-- toc --> here.\n", "<!-- toc -->") && shown("```\n<!-- toc -->\n```\n", "<!-- toc -->")
                   && shown("<!-- other -->\n", "<!-- other -->"), "")
        record("toc: no block when no heading is at those levels", Contents.block(report, levels: [5], prefix: "", newline: "\n") == nil, "")

        // Finding a table of contents and bringing it in line.
        func refreshed(_ text: String) -> String {
            let map = Styler.style(text)
            let skip: (Int) -> Bool = { $0 < map.body || map.styles[$0] & (Style.code.rawValue | Style.codeBlock.rawValue) != 0 }
            var out = text as NSString
            for edit in Contents.refresh(text as NSString, headings: map.headings, skip: skip).reversed() {
                out = out.replacingCharacters(in: edit.range, with: edit.text) as NSString
            }
            return out as String
        }
        let stale = "# T\n\n<!-- toc h2-h3 -->\n- [Old](#old)\n  - [Gone](#gone)\n\nText.\n\n## New\n\n### Under\n"
        record("toc: a stale list is written again from the headings, the rest kept",
               refreshed(stale) == "# T\n\n<!-- toc h2-h3 -->\n- [New](#new)\n  - [Under](#under)\n\nText.\n\n## New\n\n### Under\n",
               refreshed(stale).debugDescription)
        record("toc: a list in line is left as it is", refreshed(refreshed(stale)) == refreshed(stale), "")
        record("toc: a marker with no list gets one under it, at the levels the headings call for",
               refreshed("<!-- toc -->\n\n## A\n") == "<!-- toc -->\n- [A](#a)\n\n## A\n", refreshed("<!-- toc -->\n\n## A\n").debugDescription)
        let inCode = "```\n<!-- toc h2 -->\n- [x](#x)\n```\n\n## A\n"
        record("toc: a marker in code is only text", refreshed(inCode) == inCode, refreshed(inCode).debugDescription)
        record("toc: a marker Plain cannot read is left alone", refreshed("<!-- toc please -->\n- [x](#x)\n\n## A\n")
               == "<!-- toc please -->\n- [x](#x)\n\n## A\n", "")
        let windows = "<!-- toc h2 -->\r\n- [x](#x)\r\n\r\n## A\r\n"
        record("toc: \\r\\n line endings are kept", refreshed(windows) == "<!-- toc h2 -->\r\n- [A](#a)\r\n\r\n## A\r\n",
               refreshed(windows).debugDescription)
        let two = "<!-- toc h2 -->\n- [x](#x)\n\n<!-- toc h2 -->\n- [y](#y)\n\n## A\n"
        record("toc: two lists in one text both follow", refreshed(two) == "<!-- toc h2 -->\n- [A](#a)\n\n<!-- toc h2 -->\n- [A](#a)\n\n## A\n",
               refreshed(two).debugDescription)
        let quoted = "> <!-- toc h2 -->\n> - [x](#x)\n\n## A\n"
        record("toc: a list in a quote stays in it", refreshed(quoted) == "> <!-- toc h2 -->\n> - [A](#a)\n\n## A\n", refreshed(quoted).debugDescription)

        // The card: no title, three levels from the top one.
        let card = Contents.cardRows([heading(1, "T"), heading(2, "A"), heading(3, "B"), heading(4, "C"), heading(5, "D")])
        record("toc: the card leaves the title out and shows three levels", card.map(\.title) == ["A", "B", "C"], "\(card.map(\.title))")
        record("toc: a section names the one it is in, not the title",
               Contents.parents([heading(1, "T"), heading(2, "A"), heading(3, "B"), heading(2, "C")]) == [nil, nil, "A", nil], "")

        MainActor.assumeIsolated { contentsInView() }
    }

    @MainActor private static func contentsInView() {
        // No events here: each step is an undo group of its own, as each key press is in the app,
        // and what the view would do next on the main thread is done at once.
        func editor(_ text: String) -> PlainEditorView {
            let editor = PlainEditorView(frame: NSRect(x: 0, y: 0, width: 760, height: 400))
            editor.text = text
            editor.textView.undoManager?.groupsByEvent = false
            return editor
        }
        func step(_ view: PlainEditorView, _ body: () -> Void) {
            view.textView.undoManager?.beginUndoGrouping()
            body()
            view.textView.undoManager?.endUndoGrouping()
            view.textView.breakUndoCoalescing()
        }
        func settle(_ view: PlainEditorView) {
            let before = view.text
            // The styling the app does right after an edit, then what follows it.
            view.content.restyleNow()
            step(view) { view.textView.refreshContents() }
            // Nothing written: the empty group goes, as an event's empty group does in the app.
            if view.text == before { view.textView.undoManager?.undo() }
        }

        // The marker's line takes no room, but when the caret is on it: then it is there, as typed.
        let markerText = "Text.\n\n<!-- toc h2 -->\n- [A](#a)\n\n## A\n"
        let hiding = editor(markerText)
        let marker = (markerText as NSString).range(of: "<!-- toc h2 -->")
        func markerHeight() -> CGFloat {
            hiding.layoutManager.ensureLayout(for: hiding.container)
            return hiding.layoutManager.lineFragmentRect(forGlyphAt: hiding.layoutManager.glyphIndexForCharacter(at: marker.location),
                                                         effectiveRange: nil).height
        }
        hiding.textView.arm(caret: (markerText as NSString).length)
        let away = markerHeight()
        hiding.textView.arm(caret: NSMaxRange(marker))
        let there = markerHeight()
        hiding.textView.arm(caret: 0)
        let gone = markerHeight()
        record("toc: the marker's line takes no room, but with the caret on it",
               away == 0 && there == Theme.lineHeight && gone == 0, "away \(away), there \(there), gone again \(gone)")
        // ↑ and ↓ stop on it; the caret's row stays where it was, the text under it moves by that line.
        let source = markerText as NSString
        let listStart = source.range(of: "- [A]").location, blank = marker.location - 1
        func top(_ character: Int) -> CGFloat {
            hiding.layoutManager.ensureLayout(for: hiding.container)
            return hiding.layoutManager.lineFragmentRect(forGlyphAt: hiding.layoutManager.glyphIndexForCharacter(at: character),
                                                         effectiveRange: nil).minY
        }
        hiding.textView.arm(caret: listStart)
        let row = top(listStart)
        hiding.textView.moveUp(nil)
        let upCaret = hiding.textView.selectedRange().location, upMarker = top(marker.location), upList = top(listStart)
        hiding.textView.moveDown(nil)
        let downCaret = hiding.textView.selectedRange().location, downList = top(listStart)
        hiding.textView.arm(caret: blank)
        let blankRow = top(blank)
        hiding.textView.moveDown(nil)
        let intoCaret = hiding.textView.selectedRange().location, intoMarker = top(marker.location)
        hiding.textView.moveUp(nil)
        let backCaret = hiding.textView.selectedRange().location
        record("toc: ↑ and ↓ stop on the marker's line, which shows where the caret is, the list a line lower",
               upCaret == marker.location && upMarker == row && upList == row + Theme.lineHeight
                   && downCaret == listStart && downList == row
                   && intoCaret == marker.location && intoMarker == blankRow + Theme.lineHeight && backCaret == blank,
               "up \(upCaret) at \(upMarker), list \(upList), row \(row); down \(downCaret) list \(downList); "
                   + "into \(intoCaret) at \(intoMarker), blank \(blankRow); back \(backCaret)")

        // `/toc h1-h2`: the marker and the list in place of the line, the caret under it, one undo.
        let text = "# Title\n\n/toc h1-h2\n\n## One\n\n### Sub\n\n## Two\n"
        let view = editor(text)
        let typed = (text as NSString).range(of: "/toc h1-h2")
        view.textView.setSelectedRange(NSRange(location: NSMaxRange(typed), length: 0))
        step(view) { view.textView.insertContents(levels: [1, 2], replacing: typed) }
        let list = "<!-- toc h1-h2 -->\n- [Title](#title)\n  - [One](#one)\n  - [Two](#two)\n"
        let made = "# Title\n\n" + list + "\n\n## One\n\n### Sub\n\n## Two\n"
        record("toc: /toc h1-h2 writes the marker and the list in place of its line, the caret under it",
               view.text == made && view.textView.selectedRange().location == ("# Title\n\n" + list as NSString).length,
               "\(view.text.debugDescription) caret \(view.textView.selectedRange())")
        view.textView.undoManager?.undo()
        record("toc: one undo gives /toc h1-h2 back", view.text == text, view.text.debugDescription)
        let none = editor("No heading.\n")
        none.textView.setSelectedRange(NSRange(location: 3, length: 0))
        step(none) { none.textView.insertContents(levels: nil, replacing: nil) }
        record("toc: with no heading, nothing is written", none.text == "No heading.\n", none.text.debugDescription)
        let plain = editor("# Title\n\nIntro.\n\n## A\n")
        plain.textView.setSelectedRange(NSRange(location: 12, length: 0))
        step(plain) { plain.textView.insertContents(levels: nil, replacing: nil) }
        record("toc: from ⌘K on a line of text, the list goes under the line, at H2 and H3",
               plain.text == "# Title\n\nIntro.\n<!-- toc h2-h3 -->\n- [A](#a)\n\n\n## A\n", plain.text.debugDescription)

        // The list follows the user's heading edits once the caret leaves. Undo and disk writes do not update it.
        let follow = editor("# Title\n\n" + list + "\n## One\n\n## Two\n")
        let tv = follow.textView
        let one = (follow.text as NSString).range(of: "## One")
        tv.setSelectedRange(NSRange(location: NSMaxRange(one), length: 0))
        step(follow) { tv.insertText("r", replacementRange: NSRange(location: NSMaxRange(one), length: 0)) }
        settle(follow)
        record("toc: while the caret is on the heading, the list waits", follow.text.contains("- [One](#one)") && follow.text.contains("## Oner"),
               follow.text.debugDescription)
        tv.setSelectedRange(NSRange(location: (follow.text as NSString).length, length: 0))
        settle(follow)
        record("toc: once the caret leaves the heading, the list follows it", follow.text.contains("  - [Oner](#oner)")
               && !follow.text.contains("(#one)"), follow.text.debugDescription)
        tv.undoManager?.undo()
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        settle(follow)
        record("toc: one undo takes the list's update back, and it does not come again by itself",
               follow.text.contains("- [One](#one)") && follow.text.contains("## Oner"), follow.text.debugDescription)
        tv.undoManager?.undo()
        record("toc: a second undo takes the heading back", follow.text == "# Title\n\n" + list + "\n## One\n\n## Two\n",
               follow.text.debugDescription)
        let two = (follow.text as NSString).range(of: "## Two")
        step(follow) { _ = follow.apply([(range: two, text: "## Dos")], undoName: "Changes from Disk") }
        tv.setSelectedRange(NSRange(location: 3, length: 0))
        settle(follow)
        record("toc: a write from disk is not followed", follow.text.contains("(#two)") && follow.text.contains("## Dos"),
               follow.text.debugDescription)

        // An undo before the caret leaves the heading: nothing is left to follow, Redo stays.
        let redo = editor("<!-- toc h2 -->\n- [Stale](#stale)\n\n## One\n\nBody.\n")
        let rv = redo.textView
        rv.setSelectedRange(NSRange(location: ("<!-- toc h2 -->\n- [Stale](#stale)\n\n## One" as NSString).length, length: 0))
        step(redo) { rv.insertText("s", replacementRange: rv.selectedRange()) }
        redo.content.restyleNow()
        rv.undoManager?.undo()
        redo.content.restyleNow()
        rv.setSelectedRange(NSRange(location: (redo.text as NSString).length - 2, length: 0))
        rv.refreshContents()
        record("toc: an undo before the caret leaves the heading writes nothing, and Redo stays",
               redo.text.contains("[Stale](#stale)") && rv.undoManager?.canRedo == true, "\(redo.text.debugDescription) redo \(rv.undoManager?.canRedo ?? false)")

        // Two lists written again at once: one undo gives both back, byte for byte, and redo makes them again.
        let pair = "<!-- toc h2 -->\n- [A](#a)\n\n<!-- toc h2 -->\n- [A](#a)\n\n## A\n\nBody.\n"
        let both = editor(pair)
        let bv = both.textView
        let renamed = (pair as NSString).range(of: "## A")
        bv.setSelectedRange(NSRange(location: NSMaxRange(renamed), length: 0))
        step(both) { bv.insertText(" longer", replacementRange: bv.selectedRange()) }
        bv.setSelectedRange(NSRange(location: (both.text as NSString).length - 2, length: 0))
        settle(both)
        let updated = both.text
        bv.undoManager?.undo()
        let undone = both.text
        bv.undoManager?.redo()
        record("toc: two lists written again at once: one undo gives both back, redo makes them again",
               updated.components(separatedBy: "- [A longer](#a-longer)").count == 3
                   && undone == (pair as NSString).replacingCharacters(in: NSRange(location: NSMaxRange(renamed), length: 0), with: " longer")
                   && both.text == updated, "\(updated.debugDescription) / \(undone.debugDescription) / \(both.text.debugDescription)")

        // A link to a heading of the text goes there.
        let links = editor("[to b](#b)\n\n## A\n\n## B\n")
        let jumped = links.textView.openInPageLink("#b")
        record("toc: an in-page link puts the caret on its heading", jumped
               && links.textView.selectedRange().location == ("[to b](#b)\n\n## A\n\n" as NSString).length, "\(links.textView.selectedRange())")
        record("toc: a link to another file is not in-page", !links.textView.openInPageLink("other.md"), "")

        // ⌘K: `toc h1` finds the table of contents at H1; Go to Section's list completes and narrows.
        let items = Commands.paletteItems.filter { $0.action != #selector(PlainEditorView.nextChange(_:)) && $0.action != #selector(PlainEditorView.previousChange(_:)) }
        let headings = [heading(1, "Plan"), heading(2, "Part one", at: 10), heading(3, "Detail", at: 20), heading(2, "Part two", at: 30)]
        let palette = Commands.Palette(commands: Commands.commands(items, agent: nil), headings: headings, current: 2,
                                       selectedLines: 0, sections: false)
        _ = palette.view
        palette.view.frame = NSRect(x: 0, y: 0, width: 440, height: 400)
        palette.view.layoutSubtreeIfNeeded()
        record("palette: the search field takes the width after the magnifier", palette.field.frame.width > 300, "\(palette.field.frame)")
        func typeIn(_ query: String) {
            palette.field.stringValue = query
            palette.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        }
        // The footer names what Return does, word before key, small keys, no icons.
        let first = palette.selectedTitle ?? "none"
        record("palette footer: the scope, the selected command and its ↵, Close esc",
               palette.footerText == ["At the caret", "\(first) \u{21B5}", "Close esc"] && palette.footerKeyHeight == 16,
               "\(palette.footerText) \(palette.footerKeyHeight)")
        _ = palette.control(palette.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.moveDown(_:)))
        let next = palette.selectedTitle ?? "none"
        record("palette footer: moving down names the next command", next != first
               && palette.footerText == ["At the caret", "\(next) \u{21B5}", "Close esc"], "\(palette.footerText)")
        typeIn("zzzq")
        record("palette footer: no command matches, just Close", palette.footerText == ["At the caret", "Close esc"], "\(palette.footerText)")
        record("palette footer: the scope in words", Commands.Palette.scope(selectedLines: 0) == "At the caret"
               && Commands.Palette.scope(selectedLines: 1) == "On the selection" && Commands.Palette.scope(selectedLines: 3) == "On 3 lines", "")
        let lines = "one\ntwo\nthree\n" as NSString
        record("palette footer: a selection's lines, a whole line picked with its break is one",
               Commands.Palette.lines(in: NSRange(location: 1, length: 0), of: lines) == 0
                   && Commands.Palette.lines(in: NSRange(location: 0, length: 3), of: lines) == 1
                   && Commands.Palette.lines(in: NSRange(location: 0, length: 4), of: lines) == 1
                   && Commands.Palette.lines(in: NSRange(location: 2, length: 6), of: lines) == 2
                   && Commands.Palette.lines(in: NSRange(location: 0, length: lines.length), of: lines) == 3, "")
        typeIn("toc h1")
        record("palette: 'toc h1' shows the table of contents alone, at H1",
               palette.titles == ["Table of Contents"] && palette.selectedHint == "H1" && palette.typedLevels == [1],
               "\(palette.titles) \(palette.selectedHint ?? "none")")
        record("palette footer: Return's name is the command's", palette.footerText == ["At the caret", "Table of Contents \u{21B5}", "Close esc"],
               "\(palette.footerText)")
        typeIn("go")
        record("palette: 'go' finds Go to Section… under Navigate", palette.titles.first == "Go to Section…" && palette.headers.first == "Navigate",
               "\(palette.titles) \(palette.headers)")
        palette.enterSections()
        palette.view.layoutSubtreeIfNeeded()
        record("palette: in the sections, the field starts after the chip and takes the rest", palette.field.frame.minX > 80
               && palette.field.frame.width > 250, "\(palette.field.frame)")
        record("palette: Go to Section… lists the sections, the caret's selected", palette.inSections && palette.titles == headings.map(\.title)
               && palette.selectedTitle == "Detail" && palette.selectedHint == "in Part one", "\(palette.titles) \(palette.selectedTitle ?? "none")")
        record("palette footer: in the sections, an empty field: Go, Back, Close; no Complete",
               palette.footerText == ["4 sections", "Go \u{21B5}", "Back \u{232B}", "Close esc"], "\(palette.footerText)")
        typeIn("part t")
        record("palette: typing narrows the sections and completes the first that starts with it",
               palette.titles == ["Part two"] && palette.completion == "wo", "\(palette.titles) \(palette.completion ?? "none")")
        record("palette footer: with a grey completion, Complete ⇥ before Go; no Back once typed",
               palette.footerText == ["1 section", "Complete \u{21E5}", "Go \u{21B5}", "Close esc"], "\(palette.footerText)")
        typeIn("one")
        record("palette: a word inside a name finds it, with no completion", palette.titles == ["Part one"] && palette.completion == nil,
               "\(palette.titles) \(palette.completion ?? "none")")
        record("palette footer: no completion, no Complete", palette.footerText == ["1 section", "Go \u{21B5}", "Close esc"], "\(palette.footerText)")
        _ = palette.control(palette.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertTab(_:)))
        record("palette: ⇥ with no completion keeps what is typed", palette.field.stringValue == "one", palette.field.stringValue)
        typeIn("")
        _ = palette.control(palette.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.deleteBackward(_:)))
        record("palette: ⌫ in an empty field comes back to the commands", !palette.inSections && palette.headers.first == "Text",
               "\(palette.headers)")
    }
}
