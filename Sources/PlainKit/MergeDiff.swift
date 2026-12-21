import Foundation

package enum MergeDiff {
    /// The changes, notes left out: see `ChangeDiff.blocks(from:notes:to:notes:)`.
    ///
    /// A comment that is a note in either text is left out of both. If an agent removes code
    /// fences, a note the user leaves on that text may be copied into the fenced baseline, where
    /// it counts as code. Leaving it out of just one version would make it appear as a change.
    package static func diff(from baseline: [UInt16], to text: [UInt16], yaml: Bool) -> (blocks: [ChangeDiff.Block], baseline: [UInt16]) {
        let found = noted(from: baseline, to: text, yaml: yaml)
        return withoutSpaces((found.blocks, found.baseline), in: text, notes: found.notes, yaml: yaml)
    }

    /// Keep a YAML line's indent. Other changes made only of spaces or tabs are not shown. A change whose
    /// lines are the same as before once spaces and tabs are left out goes, and the baseline takes
    /// the text there, as if it had been seen. In the others, a red mark of only spaces or tabs
    /// goes, whatever took their place, and so does a tint over only spaces or tabs. A line break added or removed is a change. The lines are compared as the diff
    /// saw them: without the notes, `notes` in `text`, which the baseline of a change holds none of.
    private static func withoutSpaces(_ found: (blocks: [ChangeDiff.Block], baseline: [UInt16]), in text: [UInt16],
                                      notes: [NSRange], yaml: Bool) -> (blocks: [ChangeDiff.Block], baseline: [UInt16]) {
        func space(_ unit: UInt16) -> Bool { unit == 32 || unit == 9 }
        func blank<C: Collection>(_ units: C) -> Bool where C.Element == UInt16 { units.allSatisfy(space) }
        func units(_ range: NSRange) -> ArraySlice<UInt16> { text[range.location..<NSMaxRange(range)] }
        // The word diff treats a run of spaces and tabs as one token. An outdent to column
        // zero has an empty new range, immediately before the first character on the line.
        func indent(_ range: NSRange) -> Bool {
            let end = NSMaxRange(range)
            return yaml && (range.location == 0 || text[range.location - 1] == 10)
                && end < text.count && text[end] != 10 && text[end] != 13 && !space(text[end])
        }
        var blocks: [ChangeDiff.Block] = []
        var baseline: [UInt16] = []
        var dropped = false
        var shift = 0 // where a change starts in the baseline, less where it starts in the text
        var kept = 0 // the end of the last change kept, in the text
        for var block in found.blocks {
            let oldStart = block.lines.location + shift
            shift += block.oldLength - block.lines.length
            let old = found.baseline[oldStart..<(oldStart + block.oldLength)]
            var new = units(block.lines)
            let inside = notes.filter { $0.location >= block.lines.location && NSMaxRange($0) <= NSMaxRange(block.lines) }
            if !inside.isEmpty {
                let lines = Array(new)
                new = ChangeDiff.hiding(inside.map { NSRange(location: $0.location - block.lines.location, length: $0.length) },
                                        in: lines).units[...]
            }
            if old.lazy.filter({ !space($0) }).elementsEqual(new.lazy.filter({ !space($0) })),
               !block.edits.contains(where: { indent($0.range) && blank($0.text.utf16) && blank(units($0.range)) }) {
                // Up to here the baseline stays as it was; from here on it holds the text.
                if !dropped {
                    baseline = Array(found.baseline[..<oldStart])
                    kept = block.lines.location
                    dropped = true
                }
                continue
            }
            block.removed.removeAll { blank($0.text.utf16) && !indent($0.range) }
            block.added.removeAll { blank(units($0)) && !indent($0) }
            if dropped {
                baseline += text[kept..<block.lines.location]
                baseline += old
            }
            kept = NSMaxRange(block.lines)
            blocks.append(block)
        }
        guard dropped else { return (blocks, found.baseline) }
        baseline += text[kept...]
        return (blocks, baseline)
    }

    /// The changes with notes left out, and the notes left out of `text`.
    private static func noted(from baseline: [UInt16], to text: [UInt16], yaml: Bool) -> (blocks: [ChangeDiff.Block], baseline: [UInt16], notes: [NSRange]) {
        let oldNotes = notes(in: baseline, yaml: yaml), newNotes = notes(in: text, yaml: yaml)
        guard !oldNotes.isEmpty || !newNotes.isEmpty else {
            let found = ChangeDiff.blocks(from: baseline, notes: [], to: text, notes: [])
            return (found.blocks, found.baseline, [])
        }
        let said = Set(oldNotes.map { Array(baseline[Range($0)!]) } + newNotes.map { Array(text[Range($0)!]) })
        /// The notes found, and the same comments wherever else they are. Where two overlap, the first is cut.
        func everywhere(_ units: [UInt16], _ found: [NSRange]) -> [NSRange] {
            let same = ChangeDiff.comments(in: units).filter { said.contains(Array(units[$0])) }.map { NSRange($0) }
            return (found + same).sorted { $0.location < $1.location }
        }
        let left = everywhere(text, newNotes)
        let found = ChangeDiff.blocks(from: baseline, notes: everywhere(baseline, oldNotes), to: text, notes: left)
        return (found.blocks, found.baseline, left)
    }

    /// Where the notes of a text are, as the styler finds them. A text with no comment has none,
    /// and is not parsed for them.
    private static func notes(in units: [UInt16], yaml: Bool) -> [NSRange] {
        guard !yaml, units.count >= 4 else { return [] }
        var index = 0
        let last = units.count - 4
        while index <= last {
            if units[index] == 60, units[index + 1] == 33, units[index + 2] == 45, units[index + 3] == 45 {
                return Styler.style(String(decoding: units, as: UTF16.self)).notes.map(\.range)
            }
            index += 1
        }
        return []
    }

}
