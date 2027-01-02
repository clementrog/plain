import AppKit
import PlainKit
import UniformTypeIdentifiers

final class DocumentController: NSDocumentController {
    static let markdownType = "net.daringfireball.markdown"
    /// `.yml` and `.yaml`, and any file that is not Markdown: shown as typed, never read as Markdown.
    static let yamlType = "public.yaml"

    /// A file is Markdown by the name of the real file (`.md`, `.markdown`), shown as typed otherwise:
    /// YAML, and what an editor is handed to edit, git's `COMMIT_EDITMSG` or `git-rebase-todo`, whose
    /// `#` lines are comments, not headings.
    static func type(of url: URL) -> String {
        let markdown = UTType(markdownType)
        let kind = UTType(filenameExtension: url.pathExtension)
        if ["md", "markdown"].contains(url.pathExtension.lowercased()) { return markdownType }
        if let kind, let markdown, kind.conforms(to: markdown) { return markdownType }
        return yamlType
    }

    /// A document is always known by the real file, never by a symlink to it. A save then writes
    /// to the file the link points to, and one file opened under two names gets one tab.
    override func openDocument(withContentsOf url: URL, display displayDocument: Bool,
                               completionHandler: @escaping (NSDocument?, Bool, Error?) -> Void) {
        // Every open comes here, LaunchServices' too. A `Plain --wait` on the file learns what became of
        // it before any message about it, which waits for a click.
        if ThemeAdding.takes(url) {
            // A theme is asked about, never shown as text: as an open that was canceled, it has no message.
            let canceled = CocoaError(.userCancelled)
            Wait.noteOpened(url, document: nil, error: canceled)
            return completionHandler(nil, false, canceled)
        }
        super.openDocument(withContentsOf: FileCodec.resolve(url), display: displayDocument) { document, wasOpen, error in
            Wait.noteOpened(url, document: document, error: error)
            completionHandler(document, wasOpen, error)
            // A copy of a file on the other Mac: see RemoteCopy in HandoffRemote.swift.
            if let document = document as? Document { RemoteCopy.opened(document, wasOpen: wasOpen) }
        }
    }

    /// Everything Plain opens is Markdown text or text shown as typed, whatever name the real file has.
    override func typeForContents(of url: URL) throws -> String { Self.type(of: url) }

    override func noteNewRecentDocumentURL(_ url: URL) {
        if !Checks.running { super.noteNewRecentDocumentURL(url) }
    }
}
