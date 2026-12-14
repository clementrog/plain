import AppKit
import PlainKit
import UniformTypeIdentifiers

/// What a ⌘-click on a link does: a web link goes to the browser, a link to another Markdown
/// or YAML file opens in a new tab, any other file opens with its default app. A Markdown or YAML
/// link with a line, as agents write them (`plan.md:42`, `plan.md:42:7`, `plan.md#L42`), opens at
/// that line; on another kind of file the line is left out.
enum LinkOpener {
    /// Hands a URL to the system. Replaced in the self-test, so no browser opens.
    static var openExternally: (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// Whether an app on this Mac opens an Excalidraw file. Replaced in the checks.
    static var opensDiagrams: (URL) -> Bool = { NSWorkspace.shared.urlForApplication(toOpen: $0) != nil }
    /// The name of the app that opens a file, "Preview", for the Open pill of a picture or drawing.
    /// Replaced in the checks.
    static var appName: (URL) -> String? = { url in
        NSWorkspace.shared.urlForApplication(toOpen: url).map { FileManager.default.displayName(atPath: $0.path) }
            .map { $0.hasSuffix(".app") ? String($0.dropLast(4)) : $0 }
    }
    /// Shows a file in Finder. Replaced in the self-test.
    static var showInFinder: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    /// Opens a Markdown or YAML file in a tab, at a line if there is one. Replaced in the self-test only to observe it.
    static var openInTab: (URL, Int?) -> Void = { (NSApp.delegate as? AppDelegate)?.open($0, line: $1) }

    enum Target: Equatable {
        case web(URL)
        /// A file Plain opens itself, in a tab: Markdown or YAML. With a line, from 1, when the link names one.
        case markdown(URL, line: Int?)
        case file(URL)
        /// Anything that is not plainly a document: shown in Finder, never opened or run from a click.
        case runnable(URL)
        case nothing
    }

    static func open(_ destination: String, from document: URL?) {
        switch target(of: destination, from: document) {
        case .web(let url): openExternally(url)
        case .markdown(let url, let line): openInTab(url, line)
        case .file(let url): openExternally(url)
        case .runnable(let url): showInFinder(url)
        case .nothing: NSSound.beep()
        }
    }

    /// What `open` does with the file of a picture or drawing, as its Open pill says it: "Open in
    /// Preview", "Show in Finder". Nil when it would open nothing.
    static func openTitle(_ destination: String, from document: URL?) -> String? {
        switch target(of: destination, from: document) {
        case .file(let url): return appName(url).map { "Open in \($0)" } ?? "Open"
        case .runnable: return "Show in Finder"
        case .web, .markdown: return "Open"
        case .nothing: return nil
        }
    }

    static func target(of destination: String, from document: URL?) -> Target {
        let trimmed = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return .nothing }
        // A scheme of one letter would be a Windows drive, and one with a dot a file name and a
        // line, `plan.md:42`, not a URL.
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), scheme.count > 1, !scheme.contains(".") {
            if scheme == "file" { return local(url.path, anchor: url.fragment) }
            // The address of a link is hidden, so only the web and mail are opened from a click.
            // Other schemes can make other apps act, and are left alone.
            return ["http", "https", "mailto"].contains(scheme) ? .web(url) : .nothing
        }
        guard let (path, anchor) = path(trimmed, from: document) else { return .nothing }
        return local(path, anchor: anchor)
    }

    /// The file on this Mac a destination names: a path, or a `file:` URL. Nil for any other URL.
    static func file(_ destination: String, from document: URL?) -> URL? {
        let trimmed = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed), let scheme = url.scheme, scheme.count > 1, !scheme.contains(".") {
            return url.isFileURL ? URL(fileURLWithPath: url.path).standardizedFileURL : nil
        }
        return path(trimmed, from: document).map { URL(fileURLWithPath: $0.path).standardizedFileURL }
    }

    /// A path, absolute or relative to the folder of the document. No query; an anchor only for a line.
    private static func path(_ written: String, from document: URL?) -> (path: String, anchor: String?)? {
        var path = written
        var anchor: String?
        if let cut = path.firstIndex(where: { $0 == "#" || $0 == "?" }) {
            if path[cut] == "#" { anchor = String(path[path.index(after: cut)...]) }
            path = String(path[..<cut])
        }
        path = path.removingPercentEncoding ?? path
        guard !path.isEmpty else { return nil }
        if path.hasPrefix("~") {
            path = (path as NSString).expandingTildeInPath
        } else if !path.hasPrefix("/") {
            guard let folder = document?.deletingLastPathComponent() else { return nil }
            path = folder.appendingPathComponent(path).path
        }
        return (path, anchor)
    }

    /// A line written after a path, `:42` or `:42:7`, cut off, unless the path with it is a file.
    /// An anchor `L42` is a line too.
    static func splitLine(_ path: String, anchor: String?) -> (path: String, line: Int?) {
        var line: Int?
        if let anchor, anchor.count > 1, anchor.first == "L", let number = Int(anchor.dropFirst()) { line = number }
        guard !FileManager.default.fileExists(atPath: path) else { return (path, line) }
        var parts = path.split(separator: ":", omittingEmptySubsequences: false)
        var numbers: [Int] = []
        while parts.count > 1, numbers.count < 2, let last = parts.last, !last.isEmpty, last.allSatisfy(\.isASCII),
              let number = Int(last), number >= 0 {
            numbers.insert(number, at: 0)
            parts.removeLast()
        }
        guard let first = numbers.first else { return (path, line) }
        return (parts.joined(separator: ":"), first)
    }

    private static func local(_ written: String, anchor: String? = nil) -> Target {
        let (path, line) = splitLine(written, anchor: anchor)
        let url = URL(fileURLWithPath: path).standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return .nothing }
        if !isDirectory.boolValue, ["md", "markdown", "yml", "yaml"].contains(url.pathExtension.lowercased()) {
            return .markdown(url, line: line)
        }
        // Opened with its default app: a folder, and the kinds of file that are only read.
        // Anything that can run or make another app act (a program, a script, an app, a package,
        // an installer, a disk image, a file of an unknown kind) is shown in Finder instead.
        let values = try? url.resourceValues(forKeys: [.isExecutableKey, .isPackageKey, .contentTypeKey])
        guard let type = values?.contentType, values?.isPackage != true else { return .runnable(url) }
        if isDirectory.boolValue { return .file(url) }
        // An Excalidraw drawing is data, of a kind macOS does not know: the app the user has for it.
        if url.pathExtension.lowercased() == "excalidraw" {
            // What it leads to is what opens: a link of that name can lead to a program.
            let real = URL(fileURLWithPath: FileCodec.resolve(url).path)
            var st = stat()
            guard real.pathExtension.lowercased() == "excalidraw", stat(real.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
                  access(real.path, X_OK) != 0, opensDiagrams(real) else { return .runnable(url) }
            return .file(real)
        }
        let runs: [UTType] = [.executable, .script, .application]
        let reads: [UTType] = [.text, .image, .audiovisualContent, .pdf, .compositeContent, .spreadsheet, .presentation]
        guard values?.isExecutable != true, !runs.contains(where: type.conforms(to:)),
              reads.contains(where: type.conforms(to:)) else { return .runnable(url) }
        return .file(url)
    }
}
