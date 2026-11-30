import AppKit

/// `Plain --changes file.md`: for an agent, what the user changed in Plain since the last version
/// of the file written by someone else, as a unified diff. A save from Plain is the user's; any
/// other write to the file is someone else's. Reads the store and the file, writes nothing, and
/// works whether Plain is running or not. Saved text only: edits not saved are not on disk.
enum Changes {
    static func run(_ arguments: [String]) -> Int32 {
        guard arguments.count == 1 else {
            print("usage: Plain --changes <file>")
            return 2
        }
        let report = report(SeenStore.path(of: URL(fileURLWithPath: arguments[0])), unsavedTabs: isPlainRunning())
        print(report.text, terminator: "")
        return report.status
    }

    /// What `Plain --changes` prints for a real path, and its exit status. Send to Agent puts the same
    /// text in its handoff, taken right after its save, with no tab holding unsaved edits.
    static func report(_ path: String, unsavedTabs: Bool) -> (text: String, status: Int32) {
        guard let entry = SeenStore.read(path) else {
            return ("Plain has no record of \(path). It keeps one for each Markdown or YAML file under 1 MB once it has shown it.\n", 1)
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)), let disk = FileCodec.decode(data)?.text else {
            return ("Plain cannot read \(path) as UTF-8 text.\n", 1)
        }
        let unsaved = entry.unsaved == true && unsavedTabs
            ? "\nA tab in Plain holds edits to this file that are not saved yet. They are not on disk and not in this diff." : ""
        // As Plain saved it, and not written since, even with the same text: else someone else wrote it last.
        guard let saved = entry.saved, SeenStore.same(saved, disk), let stamp = entry.savedStamp,
              stamp == FileStamp.of(URL(fileURLWithPath: path)) else {
            return ("Nothing: the file was not saved in Plain since it was last written by someone else." + unsaved + "\n", 0)
        }
        guard var text = diff(path, other: entry.other, saved: saved) else {
            return (String(same.dropLast()) + unsaved + "\n", 0)
        }
        if !unsaved.isEmpty { text += unsaved.dropFirst() + "\n" }
        return (text, 0)
    }

    static let same = "Nothing: the file saved in Plain is the same as the last version written by someone else.\n"

    /// A unified diff from the last version someone else wrote to what the user saved. Nil when equal.
    static func diff(_ path: String, other: String?, saved: String) -> String? {
        let base = other ?? ""
        if SeenStore.same(base, saved) { return nil }
        let label = other == nil ? "/dev/null" : path
        return UnifiedDiff.make(old: base, new: saved,
                                oldLabel: "\(label)\tlast version written by someone else", newLabel: "\(path)\tsaved in Plain")
    }

    /// This build of Plain, running as the app: the same bundle id, another process.
    private static func isPlainRunning() -> Bool {
        guard let id = Bundle.main.bundleIdentifier else { return false }
        return NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .contains { $0.processIdentifier != getpid() }
    }
}

/// A unified diff, line by line, as `diff -u` writes it, with 3 lines of context. Lines are
/// compared byte by byte, line ends included.
enum UnifiedDiff {
    static let context = 3

    private static func lines(_ text: String) -> [[UInt8]] {
        var result: [[UInt8]] = []
        var line: [UInt8] = []
        for byte in text.utf8 {
            line.append(byte)
            if byte == 10 {
                result.append(line)
                line = []
            }
        }
        if !line.isEmpty { result.append(line) }
        return result
    }

    static func make(old: String, new: String, oldLabel: String, newLabel: String) -> String {
        let a = lines(old), b = lines(new)
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in b.difference(from: a) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        // Each step: a line kept, removed or added, with where it is in each text.
        var steps: [(kind: Character, old: Int, new: Int)] = []
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, removed.contains(i) {
                steps.append(("-", i, j)); i += 1
            } else if j < b.count, inserted.contains(j) {
                steps.append(("+", i, j)); j += 1
            } else {
                steps.append((" ", i, j)); i += 1; j += 1
            }
        }
        let changed = steps.indices.filter { steps[$0].kind != " " }
        guard !changed.isEmpty else { return "" }
        var out = "--- \(oldLabel)\n+++ \(newLabel)\n"
        func text(_ line: [UInt8]) -> String {
            line.last == 10 ? "\(String(decoding: line.dropLast(), as: UTF8.self))\n"
                : "\(String(decoding: line, as: UTF8.self))\n\\ No newline at end of file\n"
        }
        var first = 0
        while first < changed.count {
            var last = first
            while last + 1 < changed.count, changed[last + 1] - changed[last] <= 2 * context { last += 1 }
            let start = max(0, changed[first] - context), end = min(steps.count, changed[last] + context + 1)
            let hunk = steps[start..<end]
            let oldCount = hunk.filter { $0.kind != "+" }.count, newCount = hunk.filter { $0.kind != "-" }.count
            let oldStart = oldCount == 0 ? steps[start].old : steps[start].old + 1
            let newStart = newCount == 0 ? steps[start].new : steps[start].new + 1
            out += "@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@\n"
            for step in hunk {
                out += String(step.kind) + (step.kind == "+" ? text(b[step.new]) : text(a[step.old]))
            }
            first = last + 1
        }
        return out
    }
}
