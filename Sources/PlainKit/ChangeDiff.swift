import Foundation

/// What changed from a baseline text to the current one: lines first, then words inside the lines
/// that changed. Positions are in UTF-16 units of the current text, as the text view counts them.
/// Pure: no AppKit, safe off the main thread.
package enum ChangeDiff {
    /// Text that was in the baseline and is not any more.
    package struct Removal: Equatable, Sendable {
        /// What took its place in the current text: empty where text was only removed, then it
        /// marks the spot. Putting it back replaces this range with `text`.
        package var range: NSRange
        /// The text as it was, line ends included.
        package var text: String
    }

    /// One change: a run of lines that differ, with the words that differ inside them.
    package struct Block: Equatable, Sendable {
        /// The whole lines of the current text it covers, line ends included. Empty where lines were
        /// only removed: it then sits at the start of the line after them.
        package var lines: NSRange
        /// Added or changed text, line ends left out, in order.
        package var added: [NSRange]
        /// Removed or replaced text, in order.
        package var removed: [Removal]
        /// How long the lines it replaced were in the baseline, line ends included, in UTF-16 units.
        package var oldLength = 0
        /// Every edit as the diff found it, in order, line ends and spaces included: what took the
        /// place of each run of old text (empty where text was only removed) and that old text
        /// (empty where text was only added). Putting them all back gives the baseline's lines.
        package var edits: [Removal] = []

        /// Where the caret goes to show it: its first mark, or its first line when it has none.
        package var start: Int {
            let first = min(added.first?.location ?? Int.max, removed.first?.range.location ?? Int.max)
            return first == Int.max ? lines.location : first
        }
    }

    /// Above this many tokens on either side, a changed run of lines is shown as rewritten whole:
    /// the word diff stays quick.
    static let tokenLimit = 1500
    /// Above this many lines, both sides together, a stretch with no line found once in each text
    /// is shown as rewritten whole: the line diff stays quick.
    static let gapLimit = 2000

    package static func blocks(from baseline: String, to text: String) -> [Block] {
        blocks(from: Array(baseline.utf16), to: Array(text.utf16))
    }

    package static func blocks(from old: [UInt16], to new: [UInt16]) -> [Block] {
        if old == new { return [] }
        let oldLines = lines(old), newLines = lines(new)
        // The same lines at both ends are not looked at again: an edit in a long text leaves a small middle.
        var head = 0
        while head < oldLines.count, head < newLines.count, old[oldLines[head]] == new[newLines[head]] { head += 1 }
        var tail = 0
        while tail < oldLines.count - head, tail < newLines.count - head,
              old[oldLines[oldLines.count - 1 - tail]] == new[newLines[newLines.count - 1 - tail]] { tail += 1 }
        let oldMiddle = Array(oldLines[head..<(oldLines.count - tail)])
        let newMiddle = Array(newLines[head..<(newLines.count - tail)])
        // Each distinct line gets a number, compared unit by unit.
        var ids: [ArraySlice<UInt16>: Int] = [:]
        func id(_ slice: ArraySlice<UInt16>) -> Int {
            if let known = ids[slice] { return known }
            let next = ids.count
            ids[slice] = next
            return next
        }
        let oldIDs = oldMiddle.map { id(old[$0]) }, newIDs = newMiddle.map { id(new[$0]) }
        var result: [Block] = []
        for hunk in lineHunks(from: oldIDs, to: newIDs) {
            let newStart = head + hunk.new.lowerBound < newLines.count ? newLines[head + hunk.new.lowerBound].lowerBound : new.count
            result += split(old: old, Array(oldMiddle[hunk.old]), new: new, Array(newMiddle[hunk.new]), at: newStart)
        }
        return result
    }

    /// Up to this many old lines times new ones in a run that differs, its lines are paired up.
    static let pairLimit = 40_000

    /// A run of lines that differs, as changes. Each new line is paired with the old line it most
    /// likely came from, by the words they share, so that its words are compared with that line's
    /// only. Old lines left over are removed, new lines left over are added. Lines only removed
    /// make a change of their own; the rest, next to each other, make one.
    private static func split(old: [UInt16], _ oldLines: [Range<Int>], new: [UInt16], _ newLines: [Range<Int>], at start: Int) -> [Block] {
        func units(_ lines: [Range<Int>], _ which: Range<Int>, _ text: [UInt16], at end: Int) -> ArraySlice<UInt16> {
            guard let first = which.first, let last = which.last else { return text[end..<end] }
            return text[lines[first].lowerBound..<lines[last].upperBound]
        }
        func position(_ index: Int) -> Int { index < newLines.count ? newLines[index].lowerBound : (newLines.last?.upperBound ?? start) }
        if oldLines.isEmpty || newLines.isEmpty || oldLines.count * newLines.count > pairLimit {
            return [block(old: units(oldLines, oldLines.indices, old, at: 0), new: units(newLines, newLines.indices, new, at: start), at: start)]
        }
        let pairs = paired(old: old, oldLines, new: new, newLines) + [(oldLines.count, newLines.count)]
        var result: [Block] = []
        var current: Block?
        func close() {
            if let block = current { result.append(block) }
            current = nil
        }
        func add(_ part: Block) {
            guard var block = current else { return current = part }
            block.lines = NSUnionRange(block.lines, part.lines)
            block.added += part.added
            block.removed += part.removed
            block.edits += part.edits
            block.oldLength += part.oldLength
            current = block
        }
        var i = 0, j = 0
        for (pi, pj) in pairs {
            let oldGap = i..<pi, newGap = j..<pj
            if !oldGap.isEmpty, newGap.isEmpty {
                close()
                result.append(block(old: units(oldLines, oldGap, old, at: 0), new: new[position(j)..<position(j)], at: position(j)))
            } else if !newGap.isEmpty {
                add(block(old: units(oldLines, oldGap, old, at: 0), new: units(newLines, newGap, new, at: 0), at: position(j)))
            }
            if pi < oldLines.count {
                add(block(old: old[oldLines[pi]], new: new[newLines[pj]], at: newLines[pj].lowerBound))
            }
            i = pi + 1
            j = pj + 1
        }
        close()
        return result
    }

    /// Old and new lines that share at least half their words, in order, as many words as can be.
    private static func paired(old: [UInt16], _ oldLines: [Range<Int>], new: [UInt16], _ newLines: [Range<Int>]) -> [(Int, Int)] {
        func bag(_ units: ArraySlice<UInt16>) -> (words: [ArraySlice<UInt16>: Int], count: Int) {
            var words: [ArraySlice<UInt16>: Int] = [:]
            var count = 0
            for token in tokens(units) where kind(units[token.lowerBound]) == .word {
                words[units[token], default: 0] += 1
                count += 1
            }
            return (words, count)
        }
        let oldBags = oldLines.map { bag(old[$0]) }, newBags = newLines.map { bag(new[$0]) }
        let p = oldLines.count, q = newLines.count
        func likeness(_ i: Int, _ j: Int) -> Double {
            let a = oldBags[i], b = newBags[j]
            guard a.count + b.count > 0 else { return 0 }
            var shared = 0
            for (word, count) in a.words { shared += min(count, b.words[word] ?? 0) }
            return Double(2 * shared) / Double(a.count + b.count)
        }
        // best[i][j]: the most likeness pairing the first i old lines with the first j new ones can get.
        var best = [[Double]](repeating: [Double](repeating: 0, count: q + 1), count: p + 1)
        var like = [[Double]](repeating: [Double](repeating: 0, count: q), count: p)
        for i in 1...p {
            for j in 1...q {
                let l = likeness(i - 1, j - 1)
                like[i - 1][j - 1] = l
                best[i][j] = max(best[i - 1][j], best[i][j - 1], l >= 0.5 ? best[i - 1][j - 1] + l : 0)
            }
        }
        var pairs: [(Int, Int)] = []
        var i = p, j = q
        while i > 0, j > 0 {
            let l = like[i - 1][j - 1]
            if l >= 0.5, best[i][j] == best[i - 1][j - 1] + l {
                pairs.append((i - 1, j - 1))
                i -= 1
                j -= 1
            } else if best[i][j] == best[i - 1][j] {
                i -= 1
            } else {
                j -= 1
            }
        }
        return pairs.reversed()
    }

    /// Each line with its line end.
    static func lines(_ units: [UInt16]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var start = 0
        for index in units.indices where units[index] == 10 {
            result.append(start..<(index + 1))
            start = index + 1
        }
        if start < units.count { result.append(start..<units.count) }
        return result
    }

    /// Runs of lines that differ. Lines found once in each text, in the same order, are kept first
    /// (patience diff); the stretches between them go through `hunks`. A text with its lines
    /// shuffled then takes milliseconds, not seconds.
    static func lineHunks(from old: [Int], to new: [Int]) -> [(old: Range<Int>, new: Range<Int>)] {
        var oldCount: [Int: Int] = [:], newCount: [Int: Int] = [:], newPlace: [Int: Int] = [:]
        for id in old { oldCount[id, default: 0] += 1 }
        for (index, id) in new.enumerated() {
            newCount[id, default: 0] += 1
            newPlace[id] = index
        }
        var candidates: [(old: Int, new: Int)] = []
        for (index, id) in old.enumerated() where oldCount[id] == 1 && newCount[id] == 1 {
            candidates.append((index, newPlace[id]!))
        }
        // The longest run of them in the same order in both: patience sorting.
        var tops: [Int] = [] // index in candidates of the top of each pile
        var below = [Int](repeating: -1, count: candidates.count)
        for (index, candidate) in candidates.enumerated() {
            var low = 0, high = tops.count
            while low < high {
                let middle = (low + high) / 2
                if candidates[tops[middle]].new < candidate.new { low = middle + 1 } else { high = middle }
            }
            if low > 0 { below[index] = tops[low - 1] }
            if low == tops.count { tops.append(index) } else { tops[low] = index }
        }
        var anchors: [(old: Int, new: Int)] = []
        var index = tops.last ?? -1
        while index >= 0 {
            anchors.append(candidates[index])
            index = below[index]
        }
        anchors.reverse()
        var result: [(old: Range<Int>, new: Range<Int>)] = []
        var i = 0, j = 0
        for anchor in anchors + [(old.count, new.count)] {
            let oldGap = i..<anchor.old, newGap = j..<anchor.new
            if oldGap.count + newGap.count > gapLimit {
                result.append((oldGap, newGap))
            } else if !oldGap.isEmpty || !newGap.isEmpty {
                for hunk in hunks(from: Array(old[oldGap]), to: Array(new[newGap])) {
                    result.append((hunk.old.lowerBound + i..<hunk.old.upperBound + i, hunk.new.lowerBound + j..<hunk.new.upperBound + j))
                }
            }
            i = anchor.old + 1
            j = anchor.new + 1
        }
        return result
    }

    /// Runs that differ: what was removed from `old` and what was inserted in `new` at that place,
    /// in order, between runs that are the same.
    static func hunks<T: Equatable>(from old: [T], to new: [T]) -> [(old: Range<Int>, new: Range<Int>)] {
        let difference = new.difference(from: old)
        var removed = [Bool](repeating: false, count: old.count)
        var inserted = [Bool](repeating: false, count: new.count)
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed[offset] = true
            case .insert(let offset, _, _): inserted[offset] = true
            }
        }
        var result: [(old: Range<Int>, new: Range<Int>)] = []
        var i = 0, j = 0
        while i < old.count || j < new.count {
            if i < old.count, j < new.count, !removed[i], !inserted[j] {
                i += 1
                j += 1
                continue
            }
            let oldStart = i, newStart = j
            while i < old.count, removed[i] { i += 1 }
            while j < new.count, inserted[j] { j += 1 }
            result.append((oldStart..<i, newStart..<j))
        }
        return result
    }

    // MARK: Words

    private enum Kind { case word, space, newline, other }

    private static func kind(_ unit: UInt16) -> Kind {
        switch unit {
        case 10: return .newline
        case 32, 9, 13: return .space
        case 48...57, 65...90, 97...122, 95: return .word
        case 128...: return .word // letters with accents, other scripts, emoji: part of a word
        default: return .other
        }
    }

    /// A run of spaces: the first unit of a token tells.
    package static func isSpace(_ unit: UInt16) -> Bool { kind(unit) == .space }

    /// Words, runs of spaces, line ends, and each other sign alone. A merge goes by the same words.
    package static func tokens(_ units: ArraySlice<UInt16>) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var index = units.startIndex
        while index < units.endIndex {
            let first = kind(units[index])
            var next = index + 1
            if first == .word || first == .space {
                while next < units.endIndex, kind(units[next]) == first { next += 1 }
            }
            result.append(index..<next)
            index = next
        }
        return result
    }

    /// The changed lines `old` became `new`, which starts at `start` in the current text.
    private static func block(old: ArraySlice<UInt16>, new: ArraySlice<UInt16>, at start: Int) -> Block {
        var block = Block(lines: NSRange(location: start, length: new.count), added: [], removed: [], oldLength: old.count)
        let oldTokens = tokens(old), newTokens = tokens(new)
        var pairs: [(old: Range<Int>, new: Range<Int>)]
        if old.isEmpty || new.isEmpty || oldTokens.count > tokenLimit || newTokens.count > tokenLimit {
            pairs = [(old.startIndex..<old.endIndex, new.startIndex..<new.endIndex)]
        } else {
            let found = hunks(from: oldTokens.map { old[$0] }, to: newTokens.map { new[$0] })
            pairs = merged(found, oldTokens: oldTokens, newTokens: newTokens, new: new)
            // Mostly rewritten: one change for the whole run reads better than a word here and there.
            var kept = 0, total = 0
            var changed = IndexSet()
            for pair in found { changed.insert(integersIn: pair.new) }
            for (index, token) in newTokens.enumerated() where kind(new[token.lowerBound]) == .word {
                total += 1
                if !changed.contains(index) { kept += 1 }
            }
            if total > 0, kept * 3 < total {
                pairs = [(old.startIndex..<old.endIndex, new.startIndex..<new.endIndex)]
            }
        }
        for pair in pairs {
            let range = NSRange(location: start + pair.new.lowerBound - new.startIndex, length: pair.new.count)
            // Tinted without line ends: they are not drawn.
            var run = range.location
            for index in pair.new {
                if new[index] == 10 || new[index] == 13 {
                    let here = start + index - new.startIndex
                    if here > run { block.added.append(NSRange(location: run, length: here - run)) }
                    run = here + 1
                }
            }
            if NSMaxRange(range) > run { block.added.append(NSRange(location: run, length: NSMaxRange(range) - run)) }
            if !pair.old.isEmpty {
                block.removed.append(Removal(range: range, text: String(decoding: old[pair.old], as: UTF16.self)))
            }
            block.edits.append(Removal(range: range, text: String(decoding: old[pair.old], as: UTF16.self)))
        }
        return block
    }

    /// Token runs back to units, with two changes that only spaces part made one: "a b" changed
    /// to "c d" is one change, not two.
    private static func merged(_ found: [(old: Range<Int>, new: Range<Int>)], oldTokens: [Range<Int>], newTokens: [Range<Int>],
                               new: ArraySlice<UInt16>) -> [(old: Range<Int>, new: Range<Int>)] {
        func units(_ tokens: [Range<Int>], _ run: Range<Int>, at boundary: Int) -> Range<Int> {
            guard let first = run.first, let last = run.last else {
                let at = boundary < tokens.count ? tokens[boundary].lowerBound : (tokens.last?.upperBound ?? 0)
                return at..<at
            }
            return tokens[first].lowerBound..<tokens[last].upperBound
        }
        var result: [(old: Range<Int>, new: Range<Int>)] = []
        var previous: (old: Range<Int>, new: Range<Int>)?
        for pair in found {
            if let last = previous {
                // The tokens kept between the two: the same number on both sides.
                let between = last.new.upperBound..<pair.new.lowerBound
                if between.allSatisfy({ kind(new[newTokens[$0].lowerBound]) == .space }) {
                    previous = (last.old.lowerBound..<pair.old.upperBound, last.new.lowerBound..<pair.new.upperBound)
                    continue
                }
                result.append(last)
            }
            previous = pair
        }
        if let previous { result.append(previous) }
        // An empty old run sits where the next old token starts. Its place in the old units only
        // matters for the text it holds, which is none.
        return result.map { pair in
            (units(oldTokens, pair.old, at: pair.old.lowerBound), units(newTokens, pair.new, at: pair.new.lowerBound))
        }
    }
}

// MARK: Notes

extension ChangeDiff {
    /// The changes when notes are never part of one, whoever wrote them: both texts are compared
    /// without their notes (`notes` in each, as the styler finds them), and the changes found are
    /// put back in the places of the current text. A note on a line of its own goes with its line
    /// end. No tint covers a note, and a removal's text is the baseline's without its notes.
    ///
    /// Also gives the baseline to keep: the current text between the changes, notes included, and
    /// the baseline's text without notes in each change. It has the same changes, and the text
    /// between them is the same on both sides, as following an edit needs.
    package static func blocks(from old: [UInt16], notes oldNotes: [NSRange], to new: [UInt16],
                               notes newNotes: [NSRange]) -> (blocks: [Block], baseline: [UInt16]) {
        if oldNotes.isEmpty, newNotes.isEmpty { return (blocks(from: old, to: new), old) }
        let oldShown = hiding(oldNotes, in: old).units
        let (newShown, cuts) = hiding(newNotes, in: new)
        let found = blocks(from: oldShown, to: newShown)
        // Positions in the text without notes to the text with them: before the notes cut at
        // that place, or after them.
        var cutAt: [Int] = [], cutBefore: [Int] = [], total = 0
        for cut in cuts {
            if cutAt.last == cut.at {
                total += cut.length
                continue
            }
            cutAt.append(cut.at)
            cutBefore.append(total)
            total += cut.length
        }
        func index(_ position: Int) -> Int { // the first cut at or after a position
            var low = 0, high = cutAt.count
            while low < high {
                let middle = (low + high) / 2
                if cutAt[middle] < position { low = middle + 1 } else { high = middle }
            }
            return low
        }
        func lower(_ position: Int) -> Int {
            let i = index(position)
            return position + (i < cutBefore.count ? cutBefore[i] : total)
        }
        func upper(_ position: Int) -> Int {
            let i = index(position)
            guard i < cutAt.count, cutAt[i] == position else { return lower(position) }
            return position + (i + 1 < cutBefore.count ? cutBefore[i + 1] : total)
        }
        func place(_ range: NSRange) -> NSRange {
            if range.length == 0 { return NSRange(location: lower(range.location), length: 0) }
            let start = upper(range.location)
            return NSRange(location: start, length: lower(NSMaxRange(range)) - start)
        }
        var result: [Block] = []
        var baseline: [UInt16] = []
        baseline.reserveCapacity(new.count)
        var shift = 0 // where the next change starts in the baseline without notes, less where it starts in the text
        var kept = 0 // the end of the last change, in the text
        for block in found {
            var placed = block
            placed.lines = place(block.lines)
            placed.added = block.added.flatMap { added -> [NSRange] in
                // Split around the notes inside: none is tinted.
                var pieces: [NSRange] = []
                var start = upper(added.location)
                var i = index(added.location + 1)
                while i < cutAt.count, cutAt[i] < NSMaxRange(added) {
                    let end = lower(cutAt[i])
                    if end > start { pieces.append(NSRange(location: start, length: end - start)) }
                    start = upper(cutAt[i])
                    i += 1
                }
                let end = lower(NSMaxRange(added))
                if end > start { pieces.append(NSRange(location: start, length: end - start)) }
                return pieces
            }
            placed.removed = block.removed.map { Removal(range: place($0.range), text: $0.text) }
            placed.edits = block.edits.map { Removal(range: place($0.range), text: $0.text) }
            result.append(placed)
            let oldStart = block.lines.location + shift
            baseline += new[kept..<placed.lines.location]
            baseline += oldShown[oldStart..<(oldStart + block.oldLength)]
            kept = NSMaxRange(placed.lines)
            shift += block.oldLength - block.lines.length
        }
        baseline += new[kept...]
        return (result, baseline)
    }

    /// Every comment that holds on one line: `<!--` to the first `-->` after it on that line, in
    /// order. A `<!--` with no `-->` after it on its line is passed by, so it never takes a comment
    /// further on with it.
    static func comments(in units: [UInt16]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var index = 0
        let count = units.count
        while index + 4 <= count {
            guard units[index] == 60, units[index + 1] == 33, units[index + 2] == 45, units[index + 3] == 45 else {
                index += 1
                continue
            }
            var close = index + 4
            while close + 3 <= count, units[close] != 10, units[close] != 13,
                  !(units[close] == 45 && units[close + 1] == 45 && units[close + 2] == 62) {
                close += 1
            }
            if close + 3 <= count, units[close] == 45 {
                result.append(index..<(close + 3))
                index = close + 3
            } else {
                index += 4
            }
        }
        return result
    }

    /// A text without its notes, and where they were cut: at a position of what is left, how
    /// many units. A note that fills its line goes with its line end.
    static func hiding(_ notes: [NSRange], in units: [UInt16]) -> (units: [UInt16], cuts: [(at: Int, length: Int)]) {
        var kept: [UInt16] = []
        kept.reserveCapacity(units.count)
        var cuts: [(at: Int, length: Int)] = []
        var next = 0
        for note in notes where note.location >= next && NSMaxRange(note) <= units.count {
            var end = NSMaxRange(note)
            if note.location == 0 || units[note.location - 1] == 10 {
                if end < units.count, units[end] == 10 {
                    end += 1
                } else if end + 1 < units.count, units[end] == 13, units[end + 1] == 10 {
                    end += 2
                }
            }
            kept += units[next..<note.location]
            cuts.append((kept.count, end - note.location))
            next = end
        }
        kept += units[next...]
        return (kept, cuts)
    }
}
