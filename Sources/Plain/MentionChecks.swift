import AppKit
import PlainKit

/// `@` mentions another file. When it starts, the files it offers, and the
/// link it writes. No window; the files are made in a temp folder.
extension StyleChecks {
    static func mentions() {
        // When `@` starts a mention: at the start of a word, outside code and front matter, never in YAML.
        let cases: [(text: String, yaml: Bool, starts: Bool, label: String)] = [
            ("@plan", false, true, "at the start of the text"),
            ("see @plan", false, true, "after a blank"),
            ("one\n@plan", false, true, "at the start of a line"),
            ("- @plan", false, true, "in a list item"),
            ("(@plan", false, true, "after a (")
            , ("[@plan", false, true, "after a ["),
            ("name@mail.com", false, false, "inside a word: an address"),
            ("x `a @plan` y", false, false, "in inline code"),
            ("```\n@plan\n```\n", false, false, "in a code block"),
            ("    @plan\n", false, false, "in an indented code block"),
            ("---\nowner: @plan\n---\nText\n", false, false, "in front matter"),
            ("@plan", true, false, "in YAML"),
        ]
        for item in cases {
            let at = (item.text as NSString).range(of: "@").location
            let map = Styler.style(item.text, yaml: item.yaml)
            let starts = MentionScan.canStart(at: at, in: item.text as NSString, style: { map.styles[$0] }, body: map.body,
                                              yaml: item.yaml)
            record("mention: @ \(item.starts ? "starts" : "does not start") \(item.label)", starts == item.starts,
                   "\(item.text.debugDescription) gave \(starts)")
        }

        // A tree of files: a git repository with folders to skip, and a folder outside any repository.
        let manager = FileManager.default
        let top = FileCodec.resolve(manager.temporaryDirectory.appendingPathComponent("plain-mention-\(UUID().uuidString.prefix(8))"))
        defer { try? manager.removeItem(at: top) }
        let repo = top.appendingPathComponent("plain")
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        func write(_ path: String, _ text: String, age: Int = 0) {
            let url = top.appendingPathComponent(path)
            try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(text.utf8).write(to: url)
            try? manager.setAttributes([.modificationDate: start.addingTimeInterval(TimeInterval(-age))], ofItemAtPath: url.path)
        }
        try? manager.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
        write("plain/SPEC.md", "Intro line\n\n# The spec\n", age: 30)
        write("plain/README.md", "# Read me\n", age: 10)
        write("plain/docs/plan.md", "---\ntitle: not this\n---\n# The **plan** `v2`\n", age: 20)
        write("plain/docs/my notes.md", "No heading here.\n", age: 40)
        write("plain/docs/deep/inner.md", "## [Deep] dive\n", age: 50)
        write("plain/docs/config.yml", "# not markdown\n", age: 0)
        write("plain/docs/old.markdown", "text\n", age: 60)
        write("plain/docs/notes:x.md", "plain text\n", age: 70)
        for skipped in ["node_modules/x.md", ".hidden/h.md", ".worktrees/w/w.md", "build/b.md", "dist/d.md", ".git/g.md"] {
            write("plain/" + skipped, "# skipped\n")
        }
        write("loose/a.md", "# A\n", age: 1)
        write("loose/sub/b.md", "# B\n", age: 2)

        let plan = repo.appendingPathComponent("docs/plan.md")
        record("mention: in a git repository, the files come from its root", MentionScan.root(for: plan).path == repo.standardizedFileURL.path,
               MentionScan.root(for: plan).path)
        let loose = top.appendingPathComponent("loose/sub/b.md")
        record("mention: outside one, from the file's own folder",
               MentionScan.root(for: loose).path == top.appendingPathComponent("loose/sub").standardizedFileURL.path, MentionScan.root(for: loose).path)

        let scan = MentionScan.scan(repo)
        let want = ["README.md", "docs/plan.md", "SPEC.md", "docs/my notes.md", "docs/deep/inner.md", "docs/old.markdown", "docs/notes:x.md"]
        record("mention: the scan finds the Markdown files, most recently changed first, and skips hidden, build, dist and node_modules folders",
               scan.files.map(\.path) == want && !scan.capped, "\(scan.files.map(\.path)) capped \(scan.capped)")
        let capped = MentionScan.scan(repo, maxEntries: 50_000, maxFiles: 2)
        record("mention: the scan stops at its cap and says so", capped.files.count == 2 && capped.capped, "\(capped.files.count) \(capped.capped)")
        let few = MentionScan.scan(repo, maxEntries: 3, maxFiles: 5_000)
        record("mention: the scan stops after its number of entries", few.entries <= 4 && few.capped, "\(few.entries) \(few.capped)")

        let spec = repo.appendingPathComponent("SPEC.md")
        let order = MentionScan.order(scan.files, open: [spec, plan, repo.appendingPathComponent("docs/config.yml")], root: repo, document: plan)
        record("mention: the files open in other tabs come first, the document itself and other kinds of file left out",
               order.map(\.path) == ["SPEC.md", "README.md", "docs/my notes.md", "docs/deep/inner.md", "docs/old.markdown", "docs/notes:x.md"],
               "\(order.map(\.path))")

        let matched = MentionScan.match("pl sp", in: MentionScan.order(scan.files, open: [], root: repo, document: repo.appendingPathComponent("README.md")),
                                        rootName: "plain")
        record("mention: `pl sp` finds plain/SPEC.md first", matched.first?.path == "SPEC.md", "\(matched.map(\.path))")
        let notes = MentionScan.match("my note", in: scan.files, rootName: "plain")
        record("mention: a word in the name", notes.map(\.path) == ["docs/my notes.md"], "\(notes.map(\.path))")
        let none = MentionScan.match("zzz", in: scan.files, rootName: "plain")
        record("mention: nothing matches nonsense", none.isEmpty, "\(none.map(\.path))")
        let byFolder = MentionScan.match("deep", in: scan.files, rootName: "plain")
        record("mention: a word in the folder path", byFolder.map(\.path) == ["docs/deep/inner.md"], "\(byFolder.map(\.path))")

        // The link: the first heading, as drawn, or the name; the path from the document's folder; it opens the file.
        let links: [(file: String, from: String, link: String)] = [
            ("plain/SPEC.md", "plain/docs/plan.md", "[The spec](../SPEC.md)"),
            ("plain/docs/my notes.md", "plain/docs/plan.md", "[my notes](my%20notes.md)"),
            ("plain/docs/deep/inner.md", "plain/docs/plan.md", "[\\[Deep\\] dive](deep/inner.md)"),
            ("plain/docs/plan.md", "plain/README.md", "[The plan v2](docs/plan.md)"),
            ("plain/docs/deep/inner.md", "loose/sub/b.md", "[\\[Deep\\] dive](../../plain/docs/deep/inner.md)"),
            ("plain/docs/notes:x.md", "plain/docs/plan.md", "[notes:x](./notes:x.md)"),
        ]
        for item in links {
            let file = top.appendingPathComponent(item.file), from = top.appendingPathComponent(item.from)
            let link = MentionScan.link(to: file, from: from)
            record("mention: link to \(item.file) from \(item.from)", link == item.link, link)
            let target = String(link[link.index(after: link.lastIndex(of: "(")!)...].dropLast())
            let opens = LinkOpener.target(of: target, from: from)
            record("mention: ⌘-click on the link to \(item.file) opens it", opens == .markdown(file.standardizedFileURL, line: nil), "\(opens)")
        }
        // Parsed as a link, its address what the opener is given.
        let written = MentionScan.link(to: top.appendingPathComponent("plain/docs/my notes.md"), from: plan)
        let parsed = Styler.style("See " + written + " now.\n")
        record("mention: the text holds one Markdown link to the file", parsed.links.map(\.destination) == ["my%20notes.md"],
               "\(parsed.links.map(\.destination))")

        // Speed: a scan of this repository, and of a large folder named by PLAIN_BIG_FOLDER when it is set. Reads names and dates only.
        let here = URL(fileURLWithPath: manager.currentDirectoryPath)
        var folders = [here]
        if let big = ProcessInfo.processInfo.environment["PLAIN_BIG_FOLDER"], manager.fileExists(atPath: big) {
            folders.append(URL(fileURLWithPath: big))
        }
        for folder in folders {
            let began = Date()
            let result = MentionScan.scan(MentionScan.root(for: folder.appendingPathComponent("x.md")))
            print(String(format: "SPEED mention scan of %@: %d Markdown files in %d entries, %.0f ms%@", folder.lastPathComponent,
                         result.files.count, result.entries, Date().timeIntervalSince(began) * 1000, result.capped ? ", capped" : ""))
        }
    }
}
