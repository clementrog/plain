import AppKit
import PlainKit

/// A table with more than one column too wide for the window stays a grid.
/// Short columns keep their width, the long ones share the rest, and each cell wraps inside its
/// column. Read back from the layout, with no window.
extension StyleChecks {
    static func wrappedTables(_ face: String) {
        let first = "The importer kept dropping the last row of each batch after a restart of the worker, on the staging server only."
        let second = "Moved the check into `validate()`, added a **test** that fails on the old code, and wrote a “before / after” note."
        let text = "Intro.\n\n| # | Rank | Agent | What happened | What it did |\n|---|---|---|---|---|\n"
            + "| 1 |  | codex | \(first) | \(second) |\n"
            + "| 2 |  | claude | Short. | \(second) \(second) |\n"
            + "| 3 |  | gemini | \(first) \(first) | Short. |\n\nAfter.\n"

        func editor(_ text: String, width: CGFloat) -> (Document, PlainEditorView)? {
            let document = Document()
            guard (try? document.load(Data(text.utf8), name: "check.md")) != nil else { return nil }
            let editor = PlainEditorView(content: document.content, frame: NSRect(x: 0, y: 0, width: width, height: 400))
            editor.layoutManager.ensureLayout(for: editor.container)
            return (document, editor)
        }

        /// Every row's pipes are drawn at the same places; every character drawn in a cell is between
        /// the pipes around it; rows do not overlap, and each is as tall as its tallest cell.
        func holds(_ editor: PlainEditorView, wrappedRows: Int) -> (ok: Bool, detail: String) {
            let layout = editor.layoutManager
            guard let storage = layout.textStorage, let table = editor.content.tables.first else { return (false, "no table") }
            let string = storage.string as NSString
            let hidden = Dump.hiddenCharacters(layout)
            var reference: [CGFloat]?
            var problems: [String] = []
            var lastBottom = -CGFloat.greatestFiniteMagnitude
            var wrapped = 0
            for (index, row) in table.rows.enumerated() {
                let edges = row.pipes.map { Dump.x(of: $0, in: layout) }
                if let reference {
                    if edges.count != reference.count || zip(edges, reference).contains(where: { abs($0 - $1) > 0.3 }) {
                        problems.append("row \(index) pipes at \(edges.map { String(format: "%.1f", $0) })")
                    }
                } else {
                    reference = edges
                }
                let line = string.lineRange(for: NSRange(location: row.start, length: 0))
                var top = CGFloat.greatestFiniteMagnitude, bottom = -CGFloat.greatestFiniteMagnitude
                layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(forCharacterRange: line, actualCharacterRange: nil)) { rect, _, _, _, _ in
                    top = min(top, rect.minY); bottom = max(bottom, rect.maxY)
                }
                if top < lastBottom - 0.5 { problems.append("row \(index) starts at \(top), above the end of the row before, \(lastBottom)") }
                lastBottom = bottom
                if editor.content.wrappedRow(at: line.location) != nil, index != 1 { wrapped += 1 }
                guard index != 1 else { continue }
                // Each cell: its characters between the pipe before it and the pipe after it.
                for (cell, pipe) in row.pipes.enumerated() where cell + 1 < row.pipes.count {
                    let left = edges[cell] + Theme.advance - 0.5, right = edges[cell + 1] + 0.5
                    var lines = Set<CGFloat>()
                    // A blank where a line wraps hangs past the edge, as everywhere in AppKit: it is not drawn.
                    for character in (pipe + 1)..<row.pipes[cell + 1] where !hidden.contains(character)
                        && ![9, 32].contains(string.character(at: character)) {
                        let glyph = layout.glyphIndexForCharacter(at: character)
                        let rect = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: editor.container)
                        let x = rect.minX - Dump.columnLeft(layout)
                        lines.insert(rect.minY)
                        if x < left || x + rect.width > right + 0.5 {
                            problems.append("row \(index) cell \(cell): \(string.substring(with: NSRange(location: character, length: 1)).debugDescription) at \(String(format: "%.1f", x)), not in \(String(format: "%.1f", left))–\(String(format: "%.1f", right))")
                            break
                        }
                    }
                    if lines.count > 1, bottom - top < CGFloat(lines.count) * Theme.lineHeight - 0.5 {
                        problems.append("row \(index) cell \(cell): \(lines.count) lines in a row \(bottom - top) pt high")
                    }
                }
            }
            if wrapped != wrappedRows { problems.append("\(wrapped) wrapped rows, expected \(wrappedRows)") }
            return (problems.isEmpty, problems.prefix(4).joined(separator: "; "))
        }

        var shortEdges: [CGFloat]?
        for width: CGFloat in [520, 760, 1400] {
            guard let (document, view) = editor(text, width: width) else { record("\(face)wrapped table at \(width) pt: loads", false, ""); continue }
            let result = holds(view, wrappedRows: 4)
            let lines = Dump.lines(of: view)
            let grid = lines.filter { !$0.gridLines.isEmpty }
            record("\(face)two columns too wide, \(Int(width)) pt: a grid whose pipes line up, every cell inside its column",
                   result.ok && grid.count == 5 && Set(grid.map(\.gridLines)).count == 1 && document.content.snapshot() == text,
                   result.detail + " grid rows \(grid.count)")
            // Short columns keep their width: #, Rank and Agent are as wide in every window. In the
            // mono font, the # column is its header, " # ", wide.
            let edges = Array(lines[2].edges.prefix(4))
            let natural = !face.isEmpty || abs(edges[1] - edges[0] - 4 * Theme.advance) < 0.5
            record("\(face)two columns too wide, \(Int(width)) pt: the short columns keep their natural width",
                   lines[2].edges.count == 6 && natural && zip(edges, shortEdges ?? edges).allSatisfy { abs($0 - $1) < 0.3 }, "\(edges) at 520: \(shortEdges ?? [])")
            if shortEdges == nil { shortEdges = edges }
            record("\(face)two columns too wide, \(Int(width)) pt: the --- row is a thin line, the others taller",
                   lines[3].height == Shapes.ruleHeight && lines[2].height == Theme.lineHeight + 2 * Theme.tableRowPadding
                    && lines[4].height > Theme.lineHeight * 2, "\(lines.map(\.height))")
        }

        guard let (document, view) = editor(text, width: 760) else { return }
        let string = text as NSString
        // The caret in a row: its pipes are shown as typed, where the lines are.
        let inRow = string.range(of: "codex").location + 2
        view.textView.arm(caret: inRow)
        view.layoutManager.ensureLayout(for: view.container)
        let shown = holds(view, wrappedRows: 4)
        let revealed = Dump.lines(of: view)[4]
        record("\(face)two columns too wide, caret in a row: it shows its pipes, not the markers of another cell, the grid holds",
               shown.ok && revealed.visible.contains(" validate()") && revealed.visible.hasPrefix("| 1 |"), shown.detail + " " + revealed.visible)

        // A click on the second line of a wrapped cell puts the caret in that cell, on that line.
        let target = string.range(of: "restart").location
        let layout = view.layoutManager
        let glyph = layout.glyphIndexForCharacter(at: target)
        let rect = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: view.container)
        let hit = layout.characterIndex(for: NSPoint(x: rect.midX - 1, y: rect.midY), in: view.container,
                                        fractionOfDistanceBetweenInsertionPoints: nil)
        record("\(face)two columns too wide: a point on a wrapped line of a cell is that character",
               hit == target, "hit \(hit) expected \(target)")

        // Narrower: the columns are shared again, the text unchanged.
        view.frame.size.width = 520
        view.textView.setFrameSize(NSSize(width: 520, height: view.textView.frame.height))
        document.content.alignTables()
        layout.ensureLayout(for: view.container)
        let narrow = holds(view, wrappedRows: 4)
        record("\(face)two columns too wide, after a resize: the columns are shared again, the text unchanged",
               narrow.ok && document.content.snapshot() == text, narrow.detail)

        // Typing in a cell: one character more, the table still a grid.
        view.textView.arm(caret: string.range(of: "Short. |").location)
        view.textView.insertText("x", replacementRange: view.textView.selectedRange())
        document.content.restyleNow()
        layout.ensureLayout(for: view.container)
        let typed = holds(view, wrappedRows: 4)
        record("\(face)two columns too wide, typing in a cell: one character more, the grid holds",
               typed.ok && document.content.snapshot() == string.replacingCharacters(in: NSRange(location: string.range(of: "Short. |").location, length: 0), with: "x"),
               typed.detail)

        // Two-column table where column 1 is wide enough to starve column 2 under the old open path:
        // column 2's header stays on one line and the table takes fewer lines than before.
        let brand = "| Mon point (Notes 10:15 et midi) | Dans la Carte Graphique |\n|---|---|\n"
            + "| \"Extraordinary garden kitchen\" pas prouvé au départ | Toujours vu, 3 fois |\n"
            + "| Corvel dans 1 an : notre façon de transformer, notre quartier, pas le magasin | Corvel = un outil silencieux et solide pour ranger son bois |\n"
            + "| Quelle aventure, racontée de l'extérieur | Absente |\n"
            + "| Être plus dans le travail | Absent |\n"
        let singleRowHeight = Theme.lineHeight + 2 * Theme.tableRowPadding
        func tableLines(_ lines: [Dump.Line]) -> Int {
            lines.enumerated().filter { $0.offset != 1 && !$0.element.gridLines.isEmpty }.reduce(0) { sum, entry in
                sum + Int(((entry.element.height - 2 * Theme.tableRowPadding) / Theme.lineHeight).rounded())
            }
        }
        // Old-layout totals (column 1 unshrunk at 860 pt; equal split in mono / starved col 2 in sans at 640 pt).
        let oldBrandLines: [CGFloat: Int] = face.isEmpty ? [860: 16, 640: 9] : [860: 9, 640: 19]
        for width: CGFloat in [860, 640] {
            guard let (doc, brandView) = editor(brand, width: width) else { record("\(face)2-column table at \(Int(width)) pt: loads", false, ""); continue }
            let result = holds(brandView, wrappedRows: 5)
            let lines = Dump.lines(of: brandView)
            let total = tableLines(lines)
            let old = oldBrandLines[width] ?? 0
            record("\(face)2-column table, \(Int(width)) pt: column 2 header stays on one line and table is shorter than old layout",
                   result.ok && lines[0].height == singleRowHeight && total < old && doc.content.snapshot() == brand,
                   "\(result.detail) header h\(lines[0].height) lines \(total) (old \(old)) edges \(lines[0].edges.map { String(format: "%.1f", $0) })")
        }

        // An asymmetric 4-column table: short columns keep their natural width, and the ~300-char
        // column gets more width than the ~80-char column.
        let details1 = "The importer kept dropping the last row of each batch after a restart of the worker on the staging server, and then a second pass duplicated every accented file name because the cursor had moved past the end of the page before the checkpoint was saved to disk by the background flush loop."
        let details2 = "Moved the validation check into the parser boundary so invalid UTF-8 sequences are refused before the storage is updated, added a regression fixture covering multi-byte accents and combining marks, and verified that saving an untouched file leaves every byte on disk identical to the source."
        let notes1 = "Checked staging logs, confirmed reproduction on batch 42 and attached the trace."
        let notes2 = "Merged after review, no follow-up needed on the worker side for this release."
        let asymmetric = "| ID | Status | Details | Notes |\n|---|---|---|---|\n"
            + "| 1 | Open | \(details1) | \(notes1) |\n"
            + "| 2 | Done | \(details2) | \(notes2) |\n"
        let shortRef = "| ID | Status |\n|---|---|\n| 1 | Open |\n| 2 | Done |\n"
        if let (_, refView) = editor(shortRef, width: 1200), let (doc, asymView) = editor(asymmetric, width: 1200) {
            let refEdges = Dump.lines(of: refView)[0].edges
            let result = holds(asymView, wrappedRows: 3)
            let edges = Dump.lines(of: asymView)[0].edges
            let shortKept = edges.count == 5 && refEdges.count == 3
                && zip(edges.prefix(3), refEdges).allSatisfy { abs($0 - $1) < 0.3 }
            let detailsWidth = edges.count == 5 ? edges[3] - edges[2] - Theme.advance : 0
            let notesWidth = edges.count == 5 ? edges[4] - edges[3] - Theme.advance : 0
            record("\(face)asymmetric 4-column table, 1200 pt: short columns keep natural width, longer column gets more room",
                   result.ok && shortKept && detailsWidth > notesWidth * 1.4 && doc.content.snapshot() == asymmetric,
                   "\(result.detail) edges \(edges.map { String(format: "%.1f", $0) }) ref \(refEdges.map { String(format: "%.1f", $0) }) details \(String(format: "%.1f", detailsWidth)) notes \(String(format: "%.1f", notesWidth))")
        }

        // Typing several characters into a long cell does not move the pipes.
        if let (doc, stableView) = editor(asymmetric, width: 860) {
            let before = Dump.lines(of: stableView)[0].edges
            let at = (asymmetric as NSString).range(of: "staging server").location
            stableView.textView.arm(caret: at)
            var moved = false
            for letter in [" ", "n", "o", "d", "e", " ", "2"] {
                stableView.textView.insertText(letter, replacementRange: stableView.textView.selectedRange())
                doc.content.restyleNow()
                stableView.layoutManager.ensureLayout(for: stableView.container)
                let after = Dump.lines(of: stableView)[0].edges
                if after.count != before.count || zip(after, before).contains(where: { abs($0 - $1) > 0.01 }) {
                    moved = true
                }
            }
            let final = holds(stableView, wrappedRows: 3)
            let after = Dump.lines(of: stableView)[0].edges
            record("\(face)typing several characters in a long cell does not move the pipes",
                   final.ok && !moved,
                   "\(final.detail) before \(before.map { String(format: "%.1f", $0) }) after \(after.map { String(format: "%.1f", $0) })")
        }
    }
}
