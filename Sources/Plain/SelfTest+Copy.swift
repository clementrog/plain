import AppKit
import PlainKit

/// A click on a code block's copy button, through real mouse events, puts its code on the
/// pasteboard and changes nothing else: not the text, not the caret, not the file.
extension SelfTest {
    func testCopyButtons() async {
        let text = "Intro line.\n\n```swift\nlet x = 1\nprint(x)\n```\n\n> ```sh\n> ./build.sh --dev\n> ```\n\nLast line.\n"
        let url = write("copy/copy.md", text)
        guard let document = await open(url), let window = window(document) else {
            check("copy: opens", false)
            return
        }
        guard await keysArrive(in: document, "copy") else { return }
        let view = textView(document)
        // A pasteboard of its own: the real clipboard is left alone.
        let board = NSPasteboard(name: NSPasteboard.Name("plain-selftest-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        view.copyBoard = board
        func copied() -> String? { board.string(forType: .string) }

        let blocks = document.content.codeBlocks
        guard blocks.count == 2, let first = view.copyButtonRect(for: blocks[0]), let second = view.copyButtonRect(for: blocks[1]) else {
            check("copy: two code blocks, each with a button", false, "\(blocks.count) blocks")
            return
        }
        func center(_ rect: NSRect) -> NSPoint { view.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil) }

        await click(on: index(of: "Intro", in: document, offset: 2), in: document)
        let before = view.selectedRange()
        board.clearContents()
        await click(at: center(first), in: window)
        check("copy: a click on a block's button copies its code, without the fences", copied() == "let x = 1\nprint(x)",
              String(describing: copied()))
        check("copy: the caret stays where it was, the text is unchanged, the tab is not marked as edited",
              view.selectedRange() == before && document.content.snapshot() == text && !document.isDocumentEdited,
              "caret \(view.selectedRange()) was \(before)")
        check("copy: the button shows a tick", view.copiedCopy == blocks[0].range.location, String(describing: view.copiedCopy))
        await click(at: center(second), in: window)
        check("copy: the button of a block in a quote copies its code without the >", copied() == "./build.sh --dev",
              String(describing: copied()))

        // Pressed on the button and released away from it: nothing, as with any button.
        board.clearContents()
        postMouse(.leftMouseDown, at: center(first), in: window)
        postMouse(.leftMouseUp, at: point(of: index(of: "Last", in: document, offset: 1), in: document), in: window)
        await drain()
        check("copy: pressed on the button and released away from it, nothing is copied", copied() == nil, String(describing: copied()))
        postMouse(.leftMouseDown, at: center(first), in: window)
        postMouse(.leftMouseDragged, at: center(second), in: window)
        postMouse(.leftMouseUp, at: center(second), in: window)
        await drain()
        check("copy: pressed on one button and released on another, nothing is copied", copied() == nil, String(describing: copied()))

        // A click on the code itself still places the caret.
        let target = index(of: "print", in: document, offset: 2)
        await click(on: target, in: document)
        check("copy: a click on the code puts the caret on that character", caret(document) == target, "caret \(caret(document)) want \(target)")
        let gone = await until(CopyButton.tickSeconds + 2) { view.copiedCopy == nil }
        check("copy: the tick goes after a moment", gone)
        check("copy: the file was never written", self.text(url) == text && !document.isDocumentEdited)
    }
}
