import Foundation

/// Three versions of one text merged, as `diff3 -m` does: the version both started from, the
/// user's, and the one written on disk. Line by line first. Where a change of one side touches a
/// change of the other (overlaps it, or adjoins it with no unchanged line between), those lines are
/// merged again word by word, with the words of the change marks (`ChangeDiff.tokens`). When no
/// change of one side touches a change of the other, word by word too, the result is the user's
/// text with the other side's changes in it. A change both made the same is no conflict.
///
/// Lines are compared unit by unit (UTF-16), each with its line end: a line whose end changed
/// changed. Pure and safe off the main thread.
public enum LineMerge {
    public typealias Edit = (range: NSRange, text: String)

    /// Above this many words on one side, lines both changed are not merged word by word: the
    /// word diff stays quick.
    static let wordLimit = 4000

    /// What to do to the user's text to get the merged one: ranges of the user's text, in UTF-16
    /// units, and what replaces each, in order, never overlapping. Empty when there is nothing of
    /// theirs to add. nil when a change of theirs touches one of the user's: nothing is merged.
    /// `baseline` is what the tab's change marks will be against once merged (the user's text
    /// when nil), `yaml` whether the text is YAML, as the marks read it.
    package static func edits(base: String, mine: String, theirs: String, baseline: String? = nil, yaml: Bool = false) -> [Edit]? {
        let found = result(base: base, mine: mine, theirs: theirs, baseline: baseline, yaml: yaml)
        return found.conflicts.isEmpty ? found.edits : nil
    }

    /// Lines where a change of theirs touches one of the user's, word by word too: the user's
    /// lines stay, theirs are kept aside.
    public struct Conflict: Equatable {
        package init(range: NSRange, theirs: String, theirLines: Range<Int>, base: String) {
            self.range=range;self.theirs=theirs;self.theirLines=theirLines;self.base=base
        }
        /// The user's lines, in the merged text (the user's with the edits made).
        public var range: NSRange
        /// Their lines there, and where they are in their text, counted in lines.
        public var theirs: String
        public var theirLines: Range<Int>
        /// The base's lines there.
        public var base: String
    }

    /// Everything that can be merged, merged; the rest left as the user's lines, with theirs kept
    /// aside as conflicts. `edits` as above, never touching a conflict's lines.
    public static func result(base: String, mine: String, theirs: String, baseline: String? = nil, yaml: Bool = false)
        -> (edits: [Edit], conflicts: [Conflict]) {
        // Try a word-by-word merge first. If the marks would attribute the user's words to the disk
        // write, merge by line and leave the overlapping lines as conflicts.
        return attempt(base: base, mine: mine, theirs: theirs, baseline: baseline, yaml: yaml, byWords: true)
            ?? attempt(base: base, mine: mine, theirs: theirs, baseline: baseline, yaml: yaml, byWords: false)!
    }

    /// Nil when the marks would attribute the user's words to the disk write.
    private static func attempt(base: String, mine: String, theirs: String, baseline: String?, yaml: Bool, byWords: Bool)
        -> (edits: [Edit], conflicts: [Conflict])? {
        let text = mine
        let base = lines(base), mine = lines(mine), theirs = lines(theirs)
        var lineStarts = [0]
        lineStarts.reserveCapacity(mine.count + 1)
        for line in mine { lineStarts.append(lineStarts[lineStarts.count - 1] + line.count) }
        /// Ranges of the user's changes on lines merged word by word, in the original editor text.
        var his: [Range<Int>] = []
        /// Conflict groups: line ranges in the base, the editor and the file on disk.
        var left: [(base: Range<Int>, mine: Range<Int>, theirs: Range<Int>)] = []
        let edits = merge(base, mine, theirs, inside: { b, m, t in
            guard byWords else { return nil }
            // Lines both changed: merged again word by word, from the same base.
            func words(_ lines: ArraySlice<[UInt16]>) -> [[UInt16]] {
                let units = Array(lines.joined())
                return ChangeDiff.tokens(units[...]).map { Array(units[$0]) }
            }
            let baseWords = words(base[b]), mineWords = words(mine[m]), theirWords = words(theirs[t])
            guard max(baseWords.count, mineWords.count, theirWords.count) <= wordLimit,
                  let found = merge(baseWords, mineWords, theirWords, inside: nil) else { return nil }
            var starts = [lineStarts[m.lowerBound]]
            for word in mineWords { starts.append(starts[starts.count - 1] + word.count) }
            var shift = 0
            for hunk in hunks(from: baseWords, to: mineWords) {
                let from = hunk.base.lowerBound + shift, to = from + hunk.lines.count
                shift += hunk.lines.count - hunk.base.count
                if to > from { his.append(starts[from]..<starts[to]) }
            }
            return found
        }, conflicted: { left.append(($0, $1, $2)) })!
        guard his.isEmpty || marksSpare(his, in: text, edits, baseline: baseline ?? text, yaml: yaml) else { return nil }
        func joined(_ units: ArraySlice<[UInt16]>) -> String { String(decoding: Array(units.joined()), as: UTF16.self) }
        let conflicts = left.map { group -> Conflict in
            let start = lineStarts[group.mine.lowerBound], end = lineStarts[group.mine.upperBound]
            // Moved by the edits before it: none is inside or right at it.
            let shift = edits.reduce(0) { NSMaxRange($1.range) <= start ? $0 + ($1.text as NSString).length - $1.range.length : $0 }
            return Conflict(range: NSRange(location: start + shift, length: end - start), theirs: joined(theirs[group.theirs]),
                            theirLines: group.theirs, base: joined(base[group.base]))
        }
        return (edits, conflicts)
    }

    /// Whether the change marks against the tab's baseline (`ChangeMarks.diff`, notes left out)
    /// spare the user's edits on lines merged word by word. If any mark would include a user
    /// edit, `result` retries the entire merge by line. Every group that both sides changed
    /// differently becomes a conflict.
    private static func marksSpare(_ his: [Range<Int>], in mine: String, _ edits: [Edit], baseline: String, yaml: Bool) -> Bool {
        let text = NSMutableString(string: mine)
        for edit in edits.reversed() { text.replaceCharacters(in: edit.range, with: edit.text) }
        // Map a position in the user's text into the merged text. Edits from disk neither touch
        // nor overlap the user's changes.
        func moved(_ position: Int) -> Int {
            edits.reduce(position) { NSMaxRange($1.range) <= position ? $0 + ($1.text as NSString).length - $1.range.length : $0 }
        }
        let placed = his.map { moved($0.lowerBound)..<moved($0.upperBound) }
        let marked = MergeDiff.diff(from: Array(baseline.utf16), to: Array((text as String).utf16), yaml: yaml).blocks.flatMap(\.added)
        return !marked.contains { mark in placed.contains { $0.overlaps(mark.location..<NSMaxRange(mark)) } }
    }

    /// Units of three versions (lines, or words) merged: the edits to the user's units, in UTF-16
    /// units from the start of the first. Where both sides changed the same units, or units next
    /// to each other, `inside` is asked to merge them, given the units of each side there; without
    /// it, or when it cannot, nothing is merged, unless `conflicted` is given: it is then told of
    /// those units, left as the user's, and the rest is merged.
    private static func merge(_ base: [[UInt16]], _ mine: [[UInt16]], _ theirs: [[UInt16]],
                              inside: ((Range<Int>, Range<Int>, Range<Int>) -> [Edit]?)?,
                              conflicted: ((Range<Int>, Range<Int>, Range<Int>) -> Void)? = nil) -> [Edit]? {
        let ours = hunks(from: base, to: mine), other = hunks(from: base, to: theirs)
        // Where each of the user's units starts, in UTF-16 units.
        var starts = [0]
        starts.reserveCapacity(mine.count + 1)
        for unit in mine { starts.append(starts[starts.count - 1] + unit.count) }

        var edits: [Edit] = []
        var i = 0, j = 0
        /// The user's units minus the base's, and theirs minus the base's, over the groups passed.
        var shift = 0, theirShift = 0
        /// Word by word, the hunks each side made where the other changed nothing.
        var mineAlone: [Hunk] = [], theirsAlone: [Hunk] = []
        while i < ours.count || j < other.count {
            // A group: the hunks of both sides that overlap or adjoin, taken from the first.
            let takeOurs = j == other.count || (i < ours.count && ours[i].base.lowerBound <= other[j].base.lowerBound)
            var end = takeOurs ? ours[i].base.upperBound : other[j].base.upperBound
            let start = takeOurs ? ours[i].base.lowerBound : other[j].base.lowerBound
            let firstOurs = i, firstOther = j
            if takeOurs { i += 1 } else { j += 1 }
            while true {
                if i < ours.count, ours[i].base.lowerBound <= end {
                    end = max(end, ours[i].base.upperBound); i += 1
                } else if j < other.count, other[j].base.lowerBound <= end {
                    end = max(end, other[j].base.upperBound); j += 1
                } else { break }
            }
            let mineHunks = ours[firstOurs..<i], theirHunks = other[firstOther..<j]
            let mineShift = mineHunks.reduce(0) { $0 + $1.lines.count - $1.base.count }
            let theirsShift = theirHunks.reduce(0) { $0 + $1.lines.count - $1.base.count }
            // The user's units and theirs in this group.
            let mineHere = (start + shift)..<(end + shift + mineShift)
            let theirsHere = (start + theirShift)..<(end + theirShift + theirsShift)
            defer {
                shift += mineShift
                theirShift += theirsShift
            }
            if theirHunks.isEmpty {
                mineAlone += mineHunks
                continue
            }
            if mineHunks.isEmpty {
                // Only theirs: the user's units here are the base's, moved by the user's changes above.
                theirsAlone += theirHunks
                for hunk in theirHunks {
                    let from = hunk.base.lowerBound + shift, to = hunk.base.upperBound + shift
                    let range = NSRange(location: starts[from], length: starts[to] - starts[from])
                    edits.append((range, String(decoding: hunk.lines.joined(), as: UTF16.self)))
                }
                continue
            }
            // Both changed these units: the very same result is no conflict.
            if mine[mineHere].elementsEqual(theirs[theirsHere]) { continue }
            guard let found = inside?(start..<end, mineHere, theirsHere) else {
                guard let conflicted else { return nil }
                conflicted(start..<end, mineHere, theirsHere)
                continue
            }
            let offset = starts[mineHere.lowerBound]
            edits += found.map { (NSRange(location: $0.range.location + offset, length: $0.range.length), $0.text) }
        }
        if inside == nil, mineAlone.contains(where: { a in theirsAlone.contains { b in twice(a, b, in: base) } }) { return nil }
        return edits
    }

    /// One change made by both sides, read by each at another place: merged, its words would be
    /// there twice, or gone twice. It needs a word or sign (not a space) that both put in, or both
    /// took out. Taken as touching.
    ///
    /// Two changes that only put text in, or only take text out: one change read at two places
    /// moves along words it is made of, so what is between the two is made of what each holds
    /// ("very" put in by both, one side reading it before a space, the other after it).
    ///
    /// With a change that replaces text, a diff may read part of a shared change as that
    /// replacement, for example when both sides add a table column and one diff reads part of it as
    /// replacing the adjacent cell. Then each side's text, from the first change to the end of the second,
    /// has more in common with the other's than the words left between them and what each change
    /// kept: the change both made.
    private static func twice(_ a: Hunk, _ b: Hunk, in base: [[UInt16]]) -> Bool {
        func signs(_ run: some Sequence<[UInt16]>) -> Set<[UInt16]> { Set(run.filter { $0.first.map(ChangeDiff.isSpace) == false }) }
        guard !signs(a.lines).isDisjoint(with: signs(b.lines)) || !signs(base[a.base]).isDisjoint(with: signs(base[b.base])) else { return false }
        let (first, second) = a.base.lowerBound <= b.base.lowerBound ? (a, b) : (b, a)
        let between = Array(base[first.base.upperBound..<max(first.base.upperBound, second.base.lowerBound)])
        if (a.base.isEmpty && b.base.isEmpty) || (a.lines.isEmpty && b.lines.isEmpty) {
            return Set(between).isSubset(of: a.lines + base[a.base]) && Set(between).isSubset(of: b.lines + base[b.base])
        }
        let one = first.lines + between + base[second.base], other = base[first.base] + between + second.lines
        // If the comparison would take too long, treat the edits as touching.
        guard one.count * other.count <= 1_000_000 else { return true }
        let straight = between.count + common(Array(base[first.base]), first.lines) + common(Array(base[second.base]), second.lines)
        return common(one, other) > straight
    }

    /// How many tokens the longest run found in both, in order, not necessarily next to each other, has.
    private static func common(_ one: [[UInt16]], _ other: [[UInt16]]) -> Int {
        guard !one.isEmpty, !other.isEmpty else { return 0 }
        var ids: [[UInt16]: Int] = [:]
        func id(_ token: [UInt16]) -> Int {
            if let known = ids[token] { return known }
            ids[token] = ids.count
            return ids.count - 1
        }
        let x = one.map(id), y = other.map(id)
        var previous = [Int](repeating: 0, count: y.count + 1), row = previous
        for i in 0..<x.count {
            for j in 0..<y.count { row[j + 1] = x[i] == y[j] ? previous[j] + 1 : max(previous[j + 1], row[j]) }
            swap(&previous, &row)
        }
        return previous[y.count]
    }

    /// The merged text: the user's with the edits made.
    package static func merge(base: String, mine: String, theirs: String) -> String? {
        guard let edits = edits(base: base, mine: mine, theirs: theirs) else { return nil }
        let text = NSMutableString(string: mine)
        for edit in edits.reversed() { text.replaceCharacters(in: edit.range, with: edit.text) }
        return text as String
    }

    /// Units of base replaced by other units.
    struct Hunk {
        var base: Range<Int>
        var lines: [[UInt16]]
    }

    /// Each line with its line end, the last one without when the text has none.
    package static func lines(_ text: String) -> [[UInt16]] {
        var result: [[UInt16]] = [], line: [UInt16] = []
        for unit in text.utf16 {
            line.append(unit)
            if unit == 10 {
                result.append(line)
                line = []
            }
        }
        if !line.isEmpty { result.append(line) }
        return result
    }

    /// The changes from base to other, in order: the same units at both ends are skipped first.
    static func hunks(from base: [[UInt16]], to other: [[UInt16]]) -> [Hunk] {
        var head = 0
        while head < base.count, head < other.count, base[head] == other[head] { head += 1 }
        var tail = 0
        while tail < base.count - head, tail < other.count - head,
              base[base.count - 1 - tail] == other[other.count - 1 - tail] { tail += 1 }
        let old = Array(base[head..<(base.count - tail)]), new = Array(other[head..<(other.count - tail)])
        var removed = [Bool](repeating: false, count: old.count), inserted = [Bool](repeating: false, count: new.count)
        for change in new.difference(from: old) {
            switch change {
            case .remove(let offset, _, _): removed[offset] = true
            case .insert(let offset, _, _): inserted[offset] = true
            }
        }
        var hunks: [Hunk] = []
        var i = 0, j = 0
        while i < old.count || j < new.count {
            if i < old.count, j < new.count, !removed[i], !inserted[j] {
                i += 1; j += 1
                continue
            }
            let fromBase = i, fromOther = j
            while (i < old.count && removed[i]) || (j < new.count && inserted[j]) {
                if i < old.count && removed[i] { i += 1 } else { j += 1 }
            }
            hunks.append(Hunk(base: (head + fromBase)..<(head + i), lines: Array(new[fromOther..<j])))
        }
        return hunks
    }
}
