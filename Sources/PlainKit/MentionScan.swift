import Foundation

/// What `@` offers: the Markdown files near a document, how typing narrows them, and the link a
/// pick writes. No window here: the list itself is in Mention.swift.
package enum MentionScan {
    /// When `@` starts a mention: at the start of a word (the start of the text or of a line, after
    /// a blank or an opening bracket), so `name@mail.com` stays text; not in code or front matter,
    /// and never in YAML. `style` gives the style of a character, as styled after the `@` was typed.
    package static func canStart(at index: Int, in text: NSString, style: (Int) -> UInt64, body: Int, yaml: Bool) -> Bool {
        guard !yaml, index >= 0, index < text.length, text.character(at: index) == 0x40 else { return false }
        if index > 0 {
            guard let before = UnicodeScalar(text.character(at: index - 1)) else { return false }
            guard CharacterSet.whitespacesAndNewlines.contains(before) || "([{".unicodeScalars.contains(before) else { return false }
        }
        guard index >= body else { return false }
        let code = Style.code.rawValue | Style.codeBlock.rawValue
        return style(index) & code == 0
    }

    // MARK: The files

    /// A Markdown file the list can offer.
    package struct File: Equatable {
        package var url: URL
        /// Its path from the folder scanned, `docs/plan.md`; for an open file outside it, its full path.
        package var path: String
        package var modified: Date
    }

    /// At most this many folder entries are looked at in one scan, and this many Markdown files kept.
    package static let maxEntries = 50_000
    package static let maxFiles = 5_000
    /// Folders never gone into, besides hidden ones (`.git`, `.worktrees`, `.build`, `.next`…).
    package static let skippedFolders: Set<String> = ["node_modules", "build", "dist", "DerivedData", "target", "Pods",
                                                     "vendor", "venv", "__pycache__", "out"]

    /// Where the files are looked for: the root of the git repository the document is in, or
    /// else its own folder.
    package static func root(for document: URL) -> URL {
        let folder = document.deletingLastPathComponent().standardizedFileURL
        var candidate = folder
        while true {
            // A worktree has a `.git` file, a repository a `.git` folder.
            if FileManager.default.fileExists(atPath: candidate.appendingPathComponent(".git").path) { return candidate }
            let parent = candidate.deletingLastPathComponent()
            if parent.path == candidate.path { return folder }
            candidate = parent
        }
    }

    package static func isMarkdown(_ url: URL) -> Bool {
        ["md", "markdown"].contains(url.pathExtension.lowercased())
    }

    /// The Markdown files under `root`, most recently changed first. Reads names, and the date of
    /// each Markdown file, nothing else. Folder by folder from the top, so a cap keeps the files
    /// nearest the root. `entries` counts the names looked at; `capped` says a limit stopped the scan.
    /// Links to folders are not followed.
    package static func scan(_ root: URL, maxEntries: Int = maxEntries, maxFiles: Int = maxFiles) -> (files: [File], entries: Int, capped: Bool) {
        let top = root.standardizedFileURL.path
        var folders = [""] // paths from the root, "" for the root itself
        var next = 0
        var files: [File] = []
        var entries = 0, capped = false
        scanning: while next < folders.count {
            let relative = folders[next]
            next += 1
            let full = relative.isEmpty ? top : top + "/" + relative
            guard let handle = opendir(full) else { continue }
            defer { closedir(handle) }
            while let entry = readdir(handle) {
                let name = withUnsafeBytes(of: entry.pointee.d_name) { raw in
                    String(decoding: raw.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
                }
                if name.hasPrefix(".") { continue } // hidden, and `.` and `..`
                entries += 1
                if entries > maxEntries || files.count >= maxFiles {
                    capped = true
                    break scanning
                }
                var kind = Int32(entry.pointee.d_type)
                let lower = name.lowercased()
                let markdown = lower.hasSuffix(".md") || lower.hasSuffix(".markdown")
                // Most names are neither a folder nor Markdown: nothing more is done for them.
                guard kind == DT_DIR || kind == DT_UNKNOWN || (kind == DT_REG && markdown) else { continue }
                let path = relative.isEmpty ? name : relative + "/" + name
                var info = stat()
                if kind == DT_UNKNOWN, lstat(top + "/" + path, &info) == 0 {
                    kind = (info.st_mode & S_IFMT) == S_IFDIR ? DT_DIR : (info.st_mode & S_IFMT) == S_IFREG ? DT_REG : DT_UNKNOWN
                }
                if kind == DT_DIR {
                    if !skippedFolders.contains(name) { folders.append(path) }
                    continue
                }
                guard kind == DT_REG, markdown,
                      stat(top + "/" + path, &info) == 0 else { continue }
                let modified = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)
                                    + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9)
                files.append(File(url: URL(fileURLWithPath: top + "/" + path), path: path, modified: modified))
            }
        }
        files.sort { $0.modified > $1.modified }
        return (files, entries, capped)
    }

    /// The order of the list before any typing: the files open in other tabs first, in the order
    /// given, then the others as scanned. The document itself is left out, and each file is there once.
    package static func order(_ scanned: [File], open: [URL], root: URL, document: URL) -> [File] {
        let me = document.standardizedFileURL.path
        let prefix = root.standardizedFileURL.path + "/"
        var seen: Set<String> = [me]
        var list: [File] = []
        for url in open.map(\.standardizedFileURL) where isMarkdown(url) && !seen.contains(url.path) {
            seen.insert(url.path)
            let path = url.path.hasPrefix(prefix) ? String(url.path.dropFirst(prefix.count)) : url.path
            list.append(File(url: url, path: path, modified: .distantFuture))
        }
        for file in scanned where !seen.contains(file.url.path) {
            seen.insert(file.url.path)
            list.append(file)
        }
        return list
    }

    // MARK: Typing narrows the list

    /// The files that match what was typed after `@`, best first, the order given kept among
    /// equals. Loose, like a quick-open: each word typed must be found in the path, in the name of
    /// the folder scanned and the path from it (`pl sp` finds `plain/SPEC.md`), letters in order,
    /// not always side by side. A word found at the start of the file name counts most, then
    /// anywhere in the name, then as a piece of the path.
    package static func match(_ query: String, in files: [File], rootName: String) -> [File] {
        let words = query.lowercased().split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard !words.isEmpty else { return files }
        var scored: [(score: Int, index: Int)] = []
        for (index, file) in files.enumerated() {
            let path = (rootName + "/" + file.path).lowercased()
            let name = (file.path as NSString).lastPathComponent.lowercased()
            var score = 0
            for word in words {
                if name.hasPrefix(word) { score += 4 }
                else if name.contains(word) { score += 3 }
                else if path.contains(word) { score += 2 }
                else if isSubsequence(word, of: path) { score += 1 }
                else { score = -1; break }
            }
            if score >= 0 { scored.append((score, index)) }
        }
        scored.sort { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
        return scored.map { files[$0.index] }
    }

    private static func isSubsequence(_ word: String, of text: String) -> Bool {
        var rest = word[...]
        for character in text where character == rest.first {
            rest = rest.dropFirst()
            if rest.isEmpty { return true }
        }
        return rest.isEmpty
    }

    // MARK: The link

    /// The Markdown link a pick writes: `[title](relative/path.md)`.
    package static func link(to file: URL, from document: URL) -> String {
        "[\(escaped(title(of: file)))](\(target(of: file, from: document)))"
    }

    /// The file's first heading, as drawn, if it has one; else its name without `.md`.
    package static func title(of file: URL) -> String {
        let name = file.deletingPathExtension().lastPathComponent
        guard let handle = try? FileHandle(forReadingFrom: file) else { return name }
        defer { try? handle.close() }
        // The start of the file is enough for its first heading.
        guard let data = try? handle.read(upToCount: 64 * 1024) else { return name }
        let text = String(decoding: data, as: UTF8.self)
        let title = Styler.style(text).headings.first?.title.trimmingCharacters(in: .whitespaces) ?? ""
        return title.isEmpty ? name : title
    }

    /// The path of `file` from the folder of `document`: `plan.md`, `docs/plan.md`, `../plan.md`.
    /// The characters that would end the link or be read as something else are percent-encoded:
    /// a space is `%20`. Letters of any language stay as they are.
    package static func target(of file: URL, from document: URL) -> String {
        let from = document.deletingLastPathComponent().standardizedFileURL.pathComponents
        let to = file.standardizedFileURL.pathComponents
        var shared = 0
        while shared < from.count, shared < to.count - 1, from[shared] == to[shared] { shared += 1 }
        var parts = Array(repeating: "..", count: from.count - shared) + to[shared...]
        // `notes:x.md` would be read as an address with a scheme: `./notes:x.md` is a path.
        if parts.first?.contains(":") == true { parts.insert(".", at: 0) }
        return parts.joined(separator: "/").unicodeScalars.map { scalar -> String in
            let encoded = " %()<>#?\\".unicodeScalars.contains(scalar) || scalar.value < 0x20 || scalar.value == 0x7F
            return encoded ? String(format: "%%%02X", scalar.value) : String(scalar)
        }.joined()
    }

    /// The text of a link: a bracket or a backslash in a heading must not end it.
    private static func escaped(_ text: String) -> String {
        var out = ""
        for character in text {
            if character == "[" || character == "]" || character == "\\" { out.append("\\") }
            out.append(character)
        }
        return out
    }
}
