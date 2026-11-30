import AppKit
import PlainKit

/// A YAML file opens in a tab, from outside and from a link, and is shown as typed.
/// The Format commands and `/table` do nothing in it, Tab types two spaces, and a save writes
/// exactly what was typed.
extension SelfTest {
    func testYAML() async {
        let text = "# A comment\nname: **plain**\nlist:\n  - one\nurl: https://example.com\n"
        let url = write("yaml/config.yml", text)
        let other = write("yaml/other.yaml", "other: 1\n")
        let notes = write("yaml/notes.md", "See [the other one](other.yaml).\n")
        guard let document = await open(url) else {
            check("yaml: opens", false)
            return
        }
        check("yaml: a .yml file opens as YAML", document.fileType == DocumentController.yamlType && document.content.isYAML,
              "\(String(describing: document.fileType))")
        let before = stamp(url)
        guard await keysArrive(in: document, "yaml") else { return }
        let view = textView(document)
        func now() -> String { document.content.snapshot() }
        func position(_ needle: String, _ offset: Int = 0) -> Int { (text as NSString).range(of: needle).location + offset }
        func asTyped() -> Bool {
            let lines = drawn(document)
            return lines.count >= 5 && lines.allSatisfy { $0.hiddenCount == 0 && $0.runs.allSatisfy { $0.style == "plain" } }
        }

        check("yaml: every line is drawn as typed", asTyped(), drawn(document).map(\.description).joined(separator: "\n"))
        await click(on: position("comment"), in: document)
        check("yaml: a click on the comment line changes nothing drawn", asTyped(),
              drawn(document).map(\.description).joined(separator: "\n"))

        // Tab types two spaces, which YAML allows as indent and a tab it does not.
        view.setSelectedRange(NSRange(location: position("- one"), length: 0))
        await press(.tab)
        check("yaml: Tab types two spaces", now() == text.replacingOccurrences(of: "- one", with: "  - one"), now().debugDescription)
        await press("z", [.command])
        check("yaml: and one ⌘Z takes them back", now() == text, now().debugDescription)

        // The Format commands do nothing: through a key read before the menus, and through the menu.
        view.setSelectedRange(NSRange(location: position("plain"), length: 5))
        await press("b", [.command])
        await press(keyCode: 19, [.maskCommand, .maskAlternate])
        await press(keyCode: 28, [.maskCommand, .maskShift])
        check("yaml: ⌘B, ⌥⌘2 and ⇧⌘8 change nothing", now() == text, now().debugDescription)

        // `/table` then Return is text and a new line.
        view.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        await type("/table")
        await press(.returnKey)
        check("yaml: /table then Return is text and a new line", now() == text + "/table\n", now().debugDescription)
        check("yaml: no write before a save", stamp(url) == before && bytes(url) == Array(text.utf8))
        await press("s", [.command])
        await until(2) { !document.isDocumentEdited }
        check("yaml: ⌘S writes exactly the text", bytes(url) == Array((text + "/table\n").utf8) && !document.isDocumentEdited,
              self.text(url)?.debugDescription ?? "unreadable")

        // An empty file, where a line of Markdown would take a table: Insert Table and `/table` make none.
        guard let blank = await open(write("yaml/empty.yml", "")) else {
            check("yaml: an empty file opens", false)
            return
        }
        guard await keysArrive(in: blank, "yaml, empty file") else { return }
        await press("t", [.command, .option])
        check("yaml: ⌥⌘T in an empty file inserts no table", blank.content.snapshot().isEmpty, blank.content.snapshot().debugDescription)
        await type("/table")
        await press(.returnKey)
        check("yaml: /table then Return in an empty file is text and a new line", blank.content.snapshot() == "/table\n",
              blank.content.snapshot().debugDescription)

        // ⌘-click on a link to a .yaml file in a Markdown file opens it in a tab, as YAML.
        var external: [URL] = []
        let openExternally = LinkOpener.openExternally
        LinkOpener.openExternally = { external.append($0) }
        defer { LinkOpener.openExternally = openExternally }
        guard let markdown = await open(notes) else {
            check("yaml: the Markdown file opens", false)
            return
        }
        await click(on: index(of: "the other", in: markdown, offset: 4), in: markdown, [.command])
        await until(3) { self.document(at: other)?.editorController?.window?.isVisible == true }
        await drain()
        let opened = self.document(at: other)
        check("yaml: ⌘-click on a link to a .yaml file opens it in a tab, as YAML",
              opened?.content.isYAML == true && opened?.fileType == DocumentController.yamlType && external.isEmpty
                && frontTab(window(markdown)) === opened.flatMap { window($0) },
              "opened \(String(describing: opened?.fileType)) external \(external)")
    }
}
