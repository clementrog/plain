import AppKit
import PlainKit

/// The list of headings (⇧⌘O) and links with a line (`plan.md:42`). No window.
extension StyleChecks {
    static func outline() {
        // Every heading the styler sees, and nothing else: not a `#` line in front matter, in code or in HTML.
        let text = """
        ---
        # a comment in front matter
        title: x
        ---
        # One

        Some $x$ math and text.

        ## Two **bold** `c` [l](u) ##

        ```sh
        # a comment in code
        ```

            # indented code

        <div>
        # in HTML
        </div>

        Under one
        =========

        Under two
        ---

        > ### Quoted

        ###### Six
        #NoSpace

        """
        let source = text as NSString
        let headings = Styler.style(text).headings
        let got = headings.map { "\($0.level):\($0.title)" }
        let want = ["1:One", "2:Two bold c l", "1:Under one", "2:Under two", "3:Quoted", "6:Six"]
        record("outline: every heading, by level, its text without markers; none from front matter, code or HTML",
               got == want, "got \(got)")
        let starts = ["# One", "## Two", "Under one", "Under two", "> ###", "######"].map { source.range(of: $0).location }
        record("outline: each heading starts where its line starts", headings.map(\.lineStart) == starts,
               "got \(headings.map(\.lineStart)) want \(starts)")
        record("outline: a YAML file has no heading", Styler.style("# comment\nkey: 1\n", yaml: true).headings.isEmpty, "")
        record("outline: a text with no heading has none", Styler.style("text\n\n- item\n").headings.isEmpty, "")

        // The line a link names, counted from 1. Past the end is the last line.
        let lines = "a\nb\nc\n" as NSString
        let answers = [1, 2, 3, 9, 0].map { EditorTextView.start(ofLine: $0, in: lines) }
        record("line links: where lines 1, 2, 3, 9 and 0 start in a text that ends with a line break",
               answers == [0, 2, 4, 4, 0], "got \(answers)")
        let open = [9, 2].map { EditorTextView.start(ofLine: $0, in: "a\nb" as NSString) } + [EditorTextView.start(ofLine: 5, in: "")]
        record("line links: past the end of a text with no last line break, and in an empty text", open == [2, 2, 0], "got \(open)")

        // What a link with a line opens.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("plain-outline-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["plan.md", "notes.yaml", "data.csv"] {
            FileManager.default.createFile(atPath: folder.appendingPathComponent(name).path, contents: Data("x\n".utf8))
        }
        let from = folder.appendingPathComponent("main.md")
        func file(_ name: String) -> URL { folder.appendingPathComponent(name).standardizedFileURL }
        let plan = file("plan.md")
        let cases: [(String, LinkOpener.Target)] = [
            ("plan.md", .markdown(plan, line: nil)),
            ("plan.md:42", .markdown(plan, line: 42)),
            ("plan.md:42:7", .markdown(plan, line: 42)),
            ("plan.md#L42", .markdown(plan, line: 42)),
            ("plan.md#part", .markdown(plan, line: nil)),
            ("notes.yaml:3", .markdown(file("notes.yaml"), line: 3)),
            ("\(plan.path):42", .markdown(plan, line: 42)),
            ("file://\(plan.path):42", .markdown(plan, line: 42)),
            ("file://\(plan.path)#L42", .markdown(plan, line: 42)),
            ("data.csv:3", .file(file("data.csv"))),
            ("missing.md:42", .nothing),
            ("https://example.com/plan.md:42", .web(URL(string: "https://example.com/plan.md:42")!)),
        ]
        for (link, want) in cases {
            let got = LinkOpener.target(of: link, from: from)
            record("line links: \(link.replacingOccurrences(of: folder.path, with: "<folder>"))", got == want, "got \(got)")
        }
    }
}
