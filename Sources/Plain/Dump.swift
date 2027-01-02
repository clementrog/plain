import AppKit
import PlainKit

/// What a reader sees, as data: for each source line, the characters that are drawn
/// and how each run of them is drawn. Read back from the layout, not from the styling code.
/// What is drawn as a shape is written as that shape: `•` `◦` `▪` for bullets, `☐` `☑` for task
/// boxes, `│` for a pipe drawn as a line of a grid, `✎` for the mark of a note. The `---` row of a grid shows nothing.
enum Dump {
    struct Run: Equatable {
        var text: String
        var style: String
    }

    struct Line: CustomStringConvertible {
        var number: Int
        /// The line in the source, without its line ending.
        var range: NSRange
        var visible: String
        var hiddenCount: Int
        var runs: [Run]
        /// For a table row: where each of its pipes is drawn, from the left of the text.
        var edges: [CGFloat] = []
        /// Where each drawn line of this source line starts. More than one when it wraps.
        var starts: [CGFloat] = []
        /// How high the source line is drawn, all its drawn lines together.
        var height: CGFloat = 0
        /// For a row of a table drawn as a grid: where its vertical lines are, from the left of the text.
        var gridLines: [CGFloat] = []

        var description: String {
            let runsText = runs.map { "[\($0.style) \"\($0.text)\"]" }.joined(separator: " ")
            var text = "\(number) | \(visible)\n    hidden \(hiddenCount)  \(runsText)"
            if !edges.isEmpty { text += "\n    column edges at " + edges.map { String(format: "%.1f", $0) }.joined(separator: " ") }
            if starts.count > 1 { text += "\n    drawn lines start at " + starts.map { String(format: "%.1f", $0) }.joined(separator: " ") }
            if height.truncatingRemainder(dividingBy: Theme.lineHeight) != 0 { text += String(format: "\n    height %.1f", height) }
            if !gridLines.isEmpty { text += "\n    grid lines at " + gridLines.map { String(format: "%.1f", $0) }.joined(separator: " ") }
            return text
        }
    }

    /// Where a character is drawn, from the left of the text.
    /// From the left edge of the column, where text and tables start in a window of any width.
    static func x(of character: Int, in layout: NSLayoutManager) -> CGFloat {
        let glyph = layout.glyphIndexForCharacter(at: character)
        return layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minX + layout.location(forGlyphAt: glyph).x
            - columnLeft(layout)
    }

    static func columnLeft(_ layout: NSLayoutManager) -> CGFloat {
        (layout.textContainers.first as? ColumnContainer)?.columnLeft ?? 0
    }

    static func lines(of editor: PlainEditorView) -> [Line] {
        let layout = editor.layoutManager
        guard let storage = layout.textStorage else { return [] }
        let text = storage.string as NSString
        let hidden = hiddenCharacters(layout)
        var shaped: [Int: Shapes.Kind] = [:]
        for (index, kind) in Shapes.characters(in: NSRange(location: 0, length: text.length), of: storage,
                                               revealed: editor.textView.typesetting) {
            shaped[index] = kind
        }
        var lines: [Line] = []
        var location = 0
        var number = 0
        while location < text.length {
            var start = 0, end = 0, contentsEnd = 0
            text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
            number += 1
            var line = Line(number: number, range: NSRange(location: start, length: contentsEnd - start),
                            visible: "", hiddenCount: 0, runs: [])
            var index = start
            while index < contentsEnd {
                let character = text.rangeOfComposedCharacterSequence(at: index)
                let piece = text.substring(with: character)
                if hidden.contains(character.location) {
                    line.hiddenCount += character.length
                    // A folded address: its first character holds the `…` drawn in its place.
                    if editor.textView.typesetting.isFoldStart(character.location) {
                        line.visible += "…"
                        line.runs.append(Run(text: "…", style: "dim"))
                    }
                    // A rule is drawn in place of its hidden characters: once for the line.
                    if shaped[character.location] == .rule, line.runs.last?.style != "rule" {
                        line.visible += "───"
                        line.runs.append(Run(text: "───", style: "rule"))
                    }
                } else {
                    var piece = piece
                    var style = describe(storage.attributes(at: character.location, effectiveRange: nil))
                    switch shaped[character.location] {
                    case .bullet(let level):
                        piece = ["•", "◦", "▪"][level % 3]
                        style = "bullet"
                    case .box(let done):
                        // One box for its characters: the first one drawn stands for all.
                        if case .box = shaped[character.location - 1] { piece = "" }
                        else { piece = done ? "☑" : "☐" }
                        style = "box"
                    case .typedBox:
                        // The box the caret is inside: its last three characters, as typed, dimmed.
                        if shaped[character.location - 1] == .typedBox { piece = "" }
                        else if let box = editor.textView.typesetting.typedBox {
                            piece = text.substring(with: NSRange(location: NSMaxRange(box) - 3, length: 3))
                        }
                        style = "dim"
                    case .gridPipe:
                        piece = "│"
                        style = "line"
                    case .gridRule, .fence:
                        piece = ""
                    case .quoteBar:
                        piece = "┃"
                        style = "bar"
                    case .note:
                        piece = "✎"
                        style = "note"
                    case .rule:
                        break
                    case nil:
                        break
                    }
                    line.visible += piece
                    if piece.isEmpty {
                    } else if let last = line.runs.indices.last, line.runs[last].style == style {
                        line.runs[last].text += piece
                    } else {
                        line.runs.append(Run(text: piece, style: style))
                    }
                }
                index = character.location + character.length
            }
            // Where each drawn line starts: the first visible character of this source line on it.
            // In a wrapped table row every cell starts again at the row's top: drawn lines are told
            // apart by their height on the screen, and each starts at its leftmost character.
            let wrapped = editor.content.wrappedRow(at: start)
            var lastTop: CGFloat?
            var startsByTop: [CGFloat: CGFloat] = [:]
            var position = start
            while position < contentsEnd {
                if hidden.contains(position) {
                    position += 1
                    continue
                }
                let glyph = layout.glyphIndexForCharacter(at: position)
                var fragment = NSRange()
                let rect = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &fragment)
                let x = rect.minX + layout.location(forGlyphAt: glyph).x - columnLeft(layout)
                if wrapped != nil {
                    let top = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil).minY
                    startsByTop[top] = min(startsByTop[top] ?? x, x)
                } else if lastTop != rect.minY {
                    lastTop = rect.minY
                    line.starts.append(x)
                }
                position = max(position + 1, NSMaxRange(layout.characterRange(forGlyphRange: fragment, actualGlyphRange: nil)))
            }
            if wrapped != nil { line.starts = startsByTop.keys.sorted().compactMap { startsByTop[$0] } }
            let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: start, length: end - start), actualCharacterRange: nil)
            if glyphs.length > 0, let wrapped {
                var top = CGFloat.greatestFiniteMagnitude, bottom: CGFloat = 0
                layout.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, _, _ in
                    top = min(top, rect.minY)
                    bottom = max(bottom, rect.maxY)
                }
                line.height = bottom - top + (wrapped.rule ? 0 : Theme.tableRowPadding)
            } else if glyphs.length > 0 {
                layout.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, _, _ in line.height += rect.height }
            }
            lines.append(line)
            location = end
        }
        // Table rows: the drawn position of every pipe.
        var lineOfStart: [Int: Int] = [:]
        for (index, line) in lines.enumerated() { lineOfStart[line.range.location] = index }
        for table in editor.textView.content?.tables ?? [] {
            for row in table.rows where !row.pipes.isEmpty {
                let lineStart = text.lineRange(for: NSRange(location: row.start, length: 0)).location
                guard let index = lineOfStart[lineStart] else { continue }
                lines[index].edges = row.pipes.map { x(of: $0, in: layout) }
            }
        }
        for grid in editor.textView.content?.grids ?? [] {
            let verticals = editor.layoutManager.lines(of: grid).verticals.map { $0 - columnLeft(editor.layoutManager) }
            for row in grid.rows {
                if let index = lineOfStart[row.location] { lines[index].gridLines = verticals }
            }
        }
        return lines
    }

    /// The characters that are not drawn: those the layout holds a null glyph for, or, for a
    /// marker at the start of a line, a control glyph. Read glyph by glyph: asked by character,
    /// the layout answers for the whole cluster a hidden character is attached to.
    static func hiddenCharacters(_ layout: NSLayoutManager) -> IndexSet {
        var hidden = IndexSet()
        let storage = layout.textStorage
        let length = storage?.length ?? 0
        let count = layout.numberOfGlyphs
        var glyph = 0
        while glyph < count {
            let property = layout.propertyForGlyph(at: glyph)
            // The first character of a note is a control glyph that holds the note's mark: drawn. A note
            // on a block has its mark in the margin.
            let marker = property.contains(.controlCharacter) && storage.map {
                let character = layout.characterIndexForGlyph(at: glyph)
                if let view = layout.firstTextView as? EditorTextView,
                   !view.diagrams.hidden(in: NSRange(location: character, length: 1), revealed: view.revealedLine).isEmpty { return true }
                let style = Style.of($0.attribute(.plainStyle, at: layout.characterIndexForGlyph(at: glyph), effectiveRange: nil))
                return style.isHidden && (!style.contains(.noteStart) || style.contains(.blockNote))
            } == true
            if property.contains(.null) || marker {
                let start = layout.characterIndexForGlyph(at: glyph)
                let end = glyph + 1 < count ? layout.characterIndexForGlyph(at: glyph + 1) : length
                if end > start { hidden.insert(integersIn: start..<end) }
            }
            glyph += 1
        }
        return hidden
    }

    /// Names for what the attributes draw. "plain" is the one font in the text colour.
    static func describe(_ attributes: [NSAttributedString.Key: Any]) -> String {
        var parts: [String] = []
        if let font = attributes[.font] as? NSFont {
            let traits = NSFontManager.shared.traits(of: font)
            if traits.contains(.boldFontMask) { parts.append("bold") }
            if traits.contains(.italicFontMask) { parts.append("italic") }
            // A bold and an italic the family does not have, made up for.
            if attributes[.strokeWidth] != nil { parts.append("bold") }
            if attributes[.obliqueness] != nil { parts.append("italic") }
            // The font of the text is not named. Code and the like in another font is "mono". A level
            // 1, 2 or 3 heading's larger size is named, "21pt", "17pt" or "15pt" at 13. Any other font,
            // as the system's fallback for an emoji, is "otherfont".
            let step = font.pointSize - Theme.fontSize
            let steps = (1...3).map { Theme.headingStep(level: $0) }
            if step != 0, !steps.contains(step) {
                parts.append("otherfont")
            } else if font.familyName != Theme.font.familyName {
                parts.append(font.familyName == Theme.mono.familyName ? "mono" : "otherfont")
            }
            if step != 0, steps.contains(step) { parts.append("\(Int(font.pointSize))pt") }
        }
        if let color = attributes[.foregroundColor] as? NSColor {
            switch color {
            case Theme.text: break
            case Theme.secondary: parts.append("secondary")
            case Theme.dim: parts.append("dim")
            case Theme.link: parts.append("link")
            default: parts.append("othercolor")
            }
        }
        let style = Style.of(attributes[.plainStyle])
        if attributes[.backgroundColor] != nil || (style.contains(.code) && !style.contains(.marker)) { parts.append("background") }
        if Style.of(attributes[.plainStyle]).contains(.codeBlock) { parts.append("codeblock") }
        if let underline = attributes[.underlineStyle] as? Int, underline != 0 { parts.append("underline") }
        if let strike = attributes[.strikethroughStyle] as? Int, strike != 0 { parts.append("strike") }
        return parts.isEmpty ? "plain" : parts.joined(separator: "+")
    }
}
