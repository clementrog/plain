import AppKit
import PlainKit

/// Tabs, shortcuts, and saving that never damages a file.
extension SelfTest {
    // MARK: launch

    func testLaunch() async {
        let open = documents
        check("started with no file: one empty untitled tab",
              open.count == 1 && open[0].fileURL == nil && open[0].content.string.isEmpty
                && window(open[0])?.isVisible == true,
              "documents: \(open.map { $0.displayName ?? "?" })")
        guard let first = open.first else { return }
        check("the app is active and the tab has the keyboard",
              NSApp.isActive && NSApp.keyWindow === window(first)
                && window(first)?.firstResponder === textView(first),
              "active \(NSApp.isActive) key \(String(describing: NSApp.keyWindow))")
        await keysArrive(in: first, "launch")
        await press("n", [.command])
        let after = documents
        check("⌘N adds an untitled tab in the same window",
              after.count == 2 && after.allSatisfy { $0.fileURL == nil }
                && tabs(window(after[0])).count == 2,
              "documents \(after.count), tabs \(tabs(window(first)).count)")
        let items = NSApp.windowsMenu?.items.map { item -> String in
            "\(item.title)[\(item.keyEquivalentModifierMask.rawValue):\(item.keyEquivalent.unicodeScalars.map { String($0.value, radix: 16) }.joined())\(item.isHidden ? " hidden" : "")]"
        } ?? []
        print("NOTE  Window menu: \(items.joined(separator: ", "))")
    }

    // MARK: tabs

    private func selectedIndex(_ windows: [NSWindow]) -> Int? {
        guard let selected = frontTab(windows.first) else { return nil }
        return windows.firstIndex { $0 === selected }
    }

    func testTabs() async {
        await closeAll()
        check("no tab is left after closing every tab", documents.isEmpty)
        let names = ["a", "b", "c"]
        let urls = names.map { write("tabs/\($0).md", "\($0) line one\n\($0) line two\n\($0) line three\n") }
        var docs: [Document] = []
        for url in urls {
            if let document = await open(url) { docs.append(document) }
        }
        guard docs.count == 3 else {
            check("three files open", false, "only \(docs.count) opened")
            return
        }
        let windows = docs.compactMap { window($0) }
        let group = tabs(windows[0])
        check("three files give three tabs in one window",
              group.count == 3 && zip(group, windows).allSatisfy { $0 === $1 }
                && windows.allSatisfy { Tabs.group(of: $0) === Tabs.group(of: windows[0]) }
                && Set(windows.map { NSStringFromRect($0.frame) }).count == 1,
              "tabs \(group.count), frames \(windows.map { NSStringFromRect($0.frame) })")
        check("the tab opened last is in front", selectedIndex(windows) == 2, "selected \(String(describing: selectedIndex(windows)))")

        await open(urls[1])
        check("opening an open file again adds no tab and selects its tab",
              documents.count == 3 && tabs(windows[0]).count == 3 && selectedIndex(windows) == 1,
              "documents \(documents.count), selected \(String(describing: selectedIndex(windows)))")

        let carets = [3, 5, 7]
        let texts = docs.map { $0.content.snapshot() }
        for (document, caret) in zip(docs, carets) {
            textView(document).setSelectedRange(NSRange(location: caret, length: 0))
        }
        func untouched() -> Bool {
            zip(docs, carets).allSatisfy { textView($0).selectedRange() == NSRange(location: $1, length: 0) }
                && zip(docs, texts).allSatisfy { $0.content.string == $1 }
        }
        func describe() -> String {
            "selected \(String(describing: selectedIndex(windows))), carets \(docs.map { textView($0).selectedRange().location })"
        }
        func expect(_ name: String, tab: Int) {
            check("\(name) selects tab \(tab + 1) and no caret moves", selectedIndex(windows) == tab && untouched(), describe())
        }

        guard await keysArrive(in: docs[1], "tabs") else { return }
        await press(.right, [.command]); expect("⌘→ from tab 2", tab: 2)
        check("after a switch the new tab has the keyboard",
              NSApp.keyWindow === windows[2] && windows[2].firstResponder === textView(docs[2]))
        await keysArrive(in: docs[2], "tabs, after ⌘→")
        await press(.right, [.command]); expect("⌘→ from the last tab", tab: 0)
        await press(.left, [.command]); expect("⌘← from the first tab", tab: 2)
        await press(.left, [.command]); expect("⌘← from tab 3", tab: 1)
        await press(.tab, [.control]); expect("⌃Tab from tab 2", tab: 2)
        await press(.backTab, [.control, .shift]); expect("⌃⇧Tab from tab 3", tab: 1)
        await press("1", [.command]); expect("⌘1", tab: 0)
        await press("9", [.command]); expect("⌘9", tab: 2)
        await press("2", [.command]); expect("⌘2", tab: 1)
        await press("8", [.command]); expect("⌘8 with three tabs changes nothing, so", tab: 1)

        // ⌘⇧→ selects to the end of the line. ⌃A and ⌃E move to the beginning and end.
        await press(.right, [.command, .shift])
        check("⌘⇧→ still selects to the end of the line",
              selectedIndex(windows) == 1 && textView(docs[1]).selectedRange() == NSRange(location: 5, length: 5),
              "selection \(textView(docs[1]).selectedRange())")
        textView(docs[1]).setSelectedRange(NSRange(location: 5, length: 0))
        await press("e", [.control])
        check("⌃E goes to the end of the line", textView(docs[1]).selectedRange() == NSRange(location: 10, length: 0),
              "selection \(textView(docs[1]).selectedRange())")
        await press("a", [.control])
        check("⌃A goes to the start of the line", textView(docs[1]).selectedRange() == NSRange(location: 0, length: 0),
              "selection \(textView(docs[1]).selectedRange())")
        textView(docs[1]).setSelectedRange(NSRange(location: 5, length: 0))

        await press("w", [.command])
        check("⌘W closes the tab", documents.count == 2 && !documents.contains { $0 === docs[1] }
            && tabs(windows[0]).count == 2,
              "documents \(documents.count)")
        await press("w", [.command])
        check("⌘W again leaves one tab", documents.count == 1, "documents \(documents.count)")
        guard let last = documents.first else { return }
        let caret = textView(last).selectedRange()
        await keysArrive(in: last, "single tab")
        await press(.right, [.command])
        await press(.left, [.command])
        check("with one tab, ⌘→ and ⌘← do nothing and the caret stays",
              textView(last).selectedRange() == caret && documents.count == 1,
              "caret \(textView(last).selectedRange())")
    }

    // MARK: save

    private struct SaveCase {
        var name: String
        var original: [UInt8]
        /// Where the letter is typed, in UTF-16 units of the text.
        var caret: Int
        var expected: [UInt8]
    }

    func testSaves() async {
        let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
        let accents = "Cafe\u{301} de\u{301}ja\u{300} vu\n" // accents stored as two characters
        let cases = [
            SaveCase(name: "a byte order mark", original: bom + Array("# Title\n\nbody\n".utf8), caret: 0,
                     expected: bom + Array("Z# Title\n\nbody\n".utf8)),
            SaveCase(name: "Windows line endings", original: Array("one\r\ntwo\r\n".utf8), caret: 3,
                     expected: Array("oneZ\r\ntwo\r\n".utf8)),
            SaveCase(name: "no final newline", original: Array("no newline at end".utf8), caret: 17,
                     expected: Array("no newline at endZ".utf8)),
            SaveCase(name: "accents stored as two characters", original: Array(accents.utf8), caret: 5,
                     expected: Array("Cafe\u{301}Z de\u{301}ja\u{300} vu\n".utf8)),
            SaveCase(name: "an empty file", original: [], caret: 0, expected: Array("Z".utf8)),
        ]
        for (index, test) in cases.enumerated() {
            let url = write("save/case\(index).md", test.original)
            guard let document = await open(url) else {
                check("save, \(test.name): opens", false)
                continue
            }
            if index == 0 { await keysArrive(in: document, "save") }
            let before = stamp(url)
            await press("s", [.command])
            let wrote = stamp(url)?.inode != before?.inode
            check("save, \(test.name): open then ⌘S changes no byte (\(wrote ? "the file was rewritten" : "nothing was written"))",
                  bytes(url) == test.original && !document.isDocumentEdited)

            textView(document).setSelectedRange(NSRange(location: test.caret, length: 0))
            await type("Z")
            check("save, \(test.name): a typed letter marks the tab edited and writes nothing",
                  document.isDocumentEdited && bytes(url) == test.original,
                  "edited \(document.isDocumentEdited)")
            await press("s", [.command])
            await until(2) { !document.isDocumentEdited }
            check("save, \(test.name): edit then ⌘S changes only the typed byte",
                  bytes(url) == test.expected && !document.isDocumentEdited,
                  "on disk \(String(describing: bytes(url))) expected \(test.expected)")
        }
        check("save: no stray file is left next to the saved files",
              listing(folder.appendingPathComponent("save")) == cases.indices.map { "case\($0).md" },
              "\(listing(folder.appendingPathComponent("save")))")
    }

    // MARK: symlink

    func testSymlink() async {
        let real = write("link/sub/real.md", "real file\n")
        chmod(real.path, 0o600)
        let link = folder.appendingPathComponent("link/link.md")
        try? FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "sub/real.md")
        guard let document = await open(link) else {
            check("symlink: opens through the link", false)
            return
        }
        check("symlink: the tab is the real file", document.fileURL.map { FileCodec.resolve($0).path } == real.path,
              "\(String(describing: document.fileURL?.path))")
        textView(document).setSelectedRange(NSRange(location: 0, length: 0))
        await type("Z")
        await press("s", [.command])
        await until(2) { !document.isDocumentEdited }
        var st = stat()
        let stillLink = lstat(link.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK
        let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)
        check("symlink: after a save the link is still a link to the same file",
              stillLink && destination == "sub/real.md", "link \(stillLink) destination \(String(describing: destination))")
        check("symlink: the save went to the real file", text(real) == "Zreal file\n" && !document.isDocumentEdited,
              "\(String(describing: text(real)))")
        check("symlink: the real file keeps its permissions", stamp(real)?.mode == 0o600,
              "mode \(String(stamp(real)?.mode ?? 0, radix: 8))")
        check("symlink: opening the real file selects the same tab", await open(real) === document && documents.count == 1)
    }

    // MARK: failed save

    func testFailedSave() async {
        // A folder that cannot be written to: the new file cannot be made.
        let locked = write("locked/keep.md", "keep me\n")
        guard let document = await open(locked) else {
            check("failed save: opens", false)
            return
        }
        textView(document).setSelectedRange(NSRange(location: 0, length: 0))
        await type("Z")
        chmod(locked.deletingLastPathComponent().path, 0o555)
        await press("s", [.command])
        let alert = await sheet(on: document)
        check("failed save: an error is shown", alert != nil)
        if alert != nil { await press(.returnKey) }
        _ = await sheetGone(on: document)
        check("failed save: the file on disk is as it was", text(locked) == "keep me\n", "\(String(describing: text(locked)))")
        check("failed save: the tab is still marked edited and keeps the text",
              document.isDocumentEdited && document.content.string == "Zkeep me\n")
        check("failed save: no stray file is left", listing(locked.deletingLastPathComponent()) == ["keep.md"],
              "\(listing(locked.deletingLastPathComponent()))")
        chmod(locked.deletingLastPathComponent().path, 0o755)
        await press("s", [.command])
        await until(2) { !document.isDocumentEdited }
        check("failed save: once the folder is writable again, ⌘S saves", text(locked) == "Zkeep me\n" && !document.isDocumentEdited)

        // A read-only file: Plain must not replace it behind its permissions.
        let readOnly = write("readonly/ro.md", "read only\n")
        chmod(readOnly.path, 0o444)
        guard let second = await open(readOnly) else {
            check("read-only file: opens", false)
            return
        }
        textView(second).setSelectedRange(NSRange(location: 0, length: 0))
        await type("Z")
        await press("s", [.command])
        let refusal = await sheet(on: second)
        check("read-only file: ⌘S shows an error", refusal != nil)
        if refusal != nil { await press(.returnKey) }
        _ = await sheetGone(on: second)
        check("read-only file: unchanged on disk, same permissions, tab still edited",
              text(readOnly) == "read only\n" && stamp(readOnly)?.mode == 0o444 && second.isDocumentEdited,
              "mode \(String(stamp(readOnly)?.mode ?? 0, radix: 8))")
        chmod(readOnly.path, 0o644)

        // A file that can no longer be read: Plain cannot tell whether it changed, so it does not replace it.
        let unreadable = write("unreadable/secret.md", "cannot check\n")
        guard let third = await open(unreadable) else {
            check("unreadable file: opens while it can be read", false)
            return
        }
        textView(third).setSelectedRange(NSRange(location: 0, length: 0))
        await type("Z")
        chmod(unreadable.path, 0o200)
        await press("s", [.command])
        let blocked = await sheet(on: third)
        check("unreadable file: ⌘S shows an error", blocked != nil, "no sheet")
        if blocked != nil { await press(.returnKey) }
        _ = await sheetGone(on: third)
        chmod(unreadable.path, 0o644)
        check("unreadable file: unchanged on disk, tab still edited",
              text(unreadable) == "cannot check\n" && third.isDocumentEdited)

        // An access list that cannot be carried over: the save fails instead of dropping it.
        let restricted = write("acl/restricted.md", "restricted\n")
        let denyStatus = FileChecks.chmodTool(["+a", "everyone deny readsecurity", restricted.path])
        // The entry denies reading the access list itself, so that refusal is how it shows it is still there.
        func accessListIsDenied() -> Bool {
            errno = 0
            if let list = acl_get_link_np(restricted.path, ACL_TYPE_EXTENDED) {
                acl_free(UnsafeMutableRawPointer(list))
                return false
            }
            return errno == EACCES
        }
        guard denyStatus == 0, accessListIsDenied(), let fourth = await open(restricted) else {
            check("access list: the fixture has a deny entry and opens", false,
                  "chmod exit \(denyStatus), denied \(accessListIsDenied())")
            return
        }
        textView(fourth).setSelectedRange(NSRange(location: 0, length: 0))
        await type("Z")
        await press("s", [.command])
        let denied = await sheet(on: fourth)
        check("access list that cannot be copied: ⌘S shows an error", denied != nil)
        if denied != nil { await press(.returnKey) }
        _ = await sheetGone(on: fourth)
        check("access list that cannot be copied: file and access list unchanged, tab still edited, no stray file",
              text(restricted) == "restricted\n" && accessListIsDenied() && fourth.isDocumentEdited
                && listing(restricted.deletingLastPathComponent()) == ["restricted.md"],
              "denied \(accessListIsDenied()) \(listing(restricted.deletingLastPathComponent()))")
        FileChecks.chmodTool(["-N", restricted.path])

    }

    // MARK: conflict

    func testConflict() async {
        let url = write("conflict/notes.md", "version one\n")
        guard let document = await open(url) else {
            check("conflict: opens", false)
            return
        }
        guard await keysArrive(in: document, "conflict") else { return }
        textView(document).setSelectedRange(NSRange(location: 0, length: 0))
        await type("Z")
        // Conflicts are shown in the text (SelfTest+Conflicts.swift). This question is for a version
        // Plain cannot merge: here, one that adds a byte order mark.
        let bom = "\u{FEFF}"
        func onDisk() -> String? { bytes(url).map { String(decoding: $0, as: UTF8.self) } }

        // 1. Overwritten in place just before the save. Return gives the default answer: Cancel.
        try? FileHandle(forWritingTo: url).truncate(atOffset: 0)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.write(Data((bom + "from an agent\n").utf8))
            try? handle.close()
        }
        await press("s", [.command])
        var question = await sheet(on: document)
        check("conflict, overwritten in place: ⌘S asks which version wins", question != nil
            && labels(in: question!).contains("changed on disk"), question.map { labels(in: $0) } ?? "no sheet")
        if let question {
            let defaultButton = buttons(in: question).first { $0.keyEquivalent == "\r" }
            check("conflict: Cancel is the default answer", defaultButton?.title == "Cancel",
                  "default button \(String(describing: defaultButton?.title))")
            await press(.returnKey)
        }
        check("conflict: the question goes away", await sheetGone(on: document))
        check("conflict: after Cancel the disk keeps the other version, the tab keeps my text and stays edited",
              onDisk() == bom + "from an agent\n" && document.content.string == "Zversion one\n" && document.isDocumentEdited,
              "disk \(String(describing: text(url))) text \(document.content.string.debugDescription)")

        // 2. Escape cancels too.
        await press("s", [.command])
        question = await sheet(on: document)
        if question != nil { await press(.escape) }
        let escaped = await sheetGone(on: document)
        check("conflict: Escape cancels too",
              question != nil && escaped && onDisk() == bom + "from an agent\n" && document.isDocumentEdited)
        if !escaped, let question { _ = await clickButton("Cancel", in: question); _ = await sheetGone(on: document) }

        // 3. "Save My Version" writes my text.
        await press("s", [.command])
        question = await sheet(on: document)
        if let question { _ = await clickButton("Save My Version", in: question) }
        _ = await sheetGone(on: document)
        await until(2) { !document.isDocumentEdited }
        check("conflict: Save My Version writes my text", text(url) == "Zversion one\n" && !document.isDocumentEdited,
              "disk \(String(describing: text(url)))")

        // 4. Replaced by a new file renamed over the old one. "Load Disk Version" takes it.
        textView(document).setSelectedRange(NSRange(location: 0, length: 0))
        await type("Y")
        let replacement = url.deletingLastPathComponent().appendingPathComponent("incoming.tmp")
        try? Data((bom + "renamed over\n").utf8).write(to: replacement)
        rename(replacement.path, url.path)
        await press("s", [.command])
        question = await sheet(on: document)
        check("conflict, replaced by rename: ⌘S asks which version wins", question != nil)
        if let question { _ = await clickButton("Load Disk Version", in: question) }
        _ = await sheetGone(on: document)
        check("conflict: Load Disk Version shows the disk text, writes nothing, clears the edited mark",
              onDisk() == bom + "renamed over\n" && document.content.string == "renamed over\n" && !document.isDocumentEdited,
              "text \(document.content.string.debugDescription) edited \(document.isDocumentEdited)")

        // 5. Same bytes written again by someone else: no question, the save goes through.
        textView(document).setSelectedRange(NSRange(location: 0, length: 0))
        await type("X")
        try? Data((bom + "renamed over\n").utf8).write(to: url)
        await press("s", [.command])
        let needless = await sheet(on: document, timeout: 0.6)
        check("conflict: the same bytes written again bring no question", needless == nil && onDisk() == bom + "Xrenamed over\n"
            && !document.isDocumentEdited, "sheet \(needless != nil) disk \(String(describing: text(url)))")
        if needless != nil { await press(.returnKey); _ = await sheetGone(on: document) }

        // 6. Save chosen in the close dialog takes the same route.
        textView(document).setSelectedRange(NSRange(location: 0, length: 0))
        await type("W")
        try? Data("changed again\n".utf8).write(to: url)
        await press("w", [.command])
        let closing = await sheet(on: document)
        check("conflict: closing an edited tab asks first", closing != nil)
        if closing != nil { await press(.returnKey) } // Save is the default of the close dialog
        await pause(0.4)
        question = await sheet(on: document)
        check("conflict: Save in the close dialog asks which version wins",
              question != nil && labels(in: question!).contains("changed on disk"),
              question.map { labels(in: $0) } ?? "no sheet")
        if question != nil { await press(.returnKey) }
        _ = await sheetGone(on: document)
        check("conflict: after Cancel there, the tab stays open and edited and the disk is untouched",
              documents.contains { $0 === document } && document.isDocumentEdited && text(url) == "changed again\n")
    }

    // MARK: no write without a save

    func testNoWriteWithoutSave() async {
        let url = write("quiet/quiet.md", "untouched\n")
        let before = stamp(url)
        guard let document = await open(url) else {
            check("no write: opens", false)
            return
        }
        textView(document).setSelectedRange(NSRange(location: 0, length: 0))
        await type("Z")
        await pause(1.5)
        check("no write: an edited tab left alone writes nothing",
              document.isDocumentEdited && stamp(url) == before && text(url) == "untouched\n"
                && listing(url.deletingLastPathComponent()) == ["quiet.md"],
              "\(listing(url.deletingLastPathComponent()))")

        // ⌘W saves and closes, with no question.
        await press("w", [.command])
        let closed = await until(3) { !self.documents.contains { $0 === document } }
        check("close: ⌘W on an edited tab saves it and closes it, with no question", closed && text(url) == "Zuntouched\n",
              "closed \(closed) disk \(text(url)?.debugDescription ?? "nil")")
        if !closed { await closeAll() }

        // A deleted file: the close asks. Cancel, then Don't Save.
        let goneURL = write("quiet/gone.md", "gone\n")
        guard let gone = await open(goneURL) else { return check("no write: a second file opens", false) }
        textView(gone).setSelectedRange(NSRange(location: 0, length: 0))
        await type("Z")
        unlink(goneURL.path)
        await press("w", [.command])
        var dialog = await sheet(on: gone)
        check("no write: ⌘W on an edited tab whose file is gone asks first", dialog != nil)
        if dialog != nil { await press(.escape) }
        _ = await sheetGone(on: gone)
        check("no write: Cancel keeps the tab and the text, and makes no file",
              documents.contains { $0 === gone } && gone.content.string == "Zgone\n" && listing(url.deletingLastPathComponent()) == ["quiet.md"])

        await press("w", [.command])
        dialog = await sheet(on: gone)
        // Put back meanwhile: Don't Save still leaves it alone.
        try? Data("gone\n".utf8).write(to: goneURL)
        if let dialog { await dontSave(dialog) }
        await until(3) { !self.documents.contains { $0 === gone } }
        await drain()
        check("no write: Don't Save closes the tab and writes nothing",
              !documents.contains { $0 === gone } && text(goneURL) == "gone\n" && listing(url.deletingLastPathComponent()) == ["gone.md", "quiet.md"])
    }

    /// The button of the close dialog that is neither Save nor Cancel.
    func dontSave(_ dialog: NSWindow) async {
        let button = buttons(in: dialog).first { $0.keyEquivalent != "\r" && $0.keyEquivalent != "\u{1B}" && $0.title != "Cancel" }
        print("NOTE  close dialog buttons: \(buttons(in: dialog).map { $0.title })")
        if let button { DispatchQueue.main.async { button.performClick(nil) } }
        await drain()
    }

    // MARK: refusal

    func testRefusal() async {
        let rejected: [(String, [UInt8])] = [
            ("Latin-1 text", Array("caf".utf8) + [0xE9, 0x0A]),
            ("UTF-16 text", [0xFF, 0xFE, 0x68, 0x00, 0x69, 0x00]),
            ("a cut-off character", Array("ok ".utf8) + [0xE2, 0x82]),
            ("an overlong sequence", [0xC0, 0xAF]),
            ("a lone surrogate", [0xED, 0xA0, 0x80]),
        ]
        for (name, bytes) in rejected {
            check("refuse: \(name) is not decoded", FileCodec.decode(Data(bytes)) == nil)
        }
        let url = write("refuse/latin1.md", rejected[0].1)
        let before = stamp(url)
        let count = documents.count
        DispatchQueue.main.async { self.appDelegate.open(url) }
        let shown = await until(3) { NSApp.modalWindow != nil }
        let message = NSApp.modalWindow.map { labels(in: $0) } ?? ""
        check("refuse: a file that is not UTF-8 gets a message", shown && message.contains("UTF-8"), "message: \(message)")
        if shown {
            await pause(0.3)
            await press(.returnKey)
            await until(3) { NSApp.modalWindow == nil }
        }
        check("refuse: no tab is opened for it and the file is untouched",
              documents.count == count && document(at: url) == nil && stamp(url) == before && bytes(url) == rejected[0].1,
              "documents \(documents.count)")
    }

    // MARK: quit

    /// ⌘Q saves and quits, with no question. With edits Plain cannot save by itself it asks, and Cancel
    /// keeps the app, the tab and the text. The quit itself is held back, or this run would end.
    func testQuit() async {
        var quits = 0
        appDelegate.onQuit = { quits += 1 }
        defer { appDelegate.onQuit = nil }
        let url = write("quit/unsaved.md", "keep\n")
        guard let document = await open(url) else {
            check("quit: opens", false)
            return
        }
        textView(document).setSelectedRange(NSRange(location: 0, length: 0))
        await type("Z")
        post(characters: "q", code: 12, [.command])
        let quit = await until(3) { quits == 1 }
        check("quit: ⌘Q with unsaved edits saves them and quits, with no question", quit && text(url) == "Zkeep\n"
              && NSApp.modalWindow == nil && window(document)?.attachedSheet == nil, "quits \(quits) disk \(text(url)?.debugDescription ?? "nil")")
        await closeAll()

        // Two: the file of one is gone.
        let goneURL = write("quit/gone.md", "gone\n"), otherURL = write("quit/other.md", "other\n")
        guard let gone = await open(goneURL) else { return check("quit: opens again", false) }
        textView(gone).setSelectedRange(NSRange(location: 0, length: 0))
        await type("Z")
        unlink(goneURL.path)
        guard let other = await open(otherURL) else { return check("quit: a second file opens", false) }
        textView(other).setSelectedRange(NSRange(location: 0, length: 0))
        await type("Z")
        post(characters: "q", code: 12, [.command])
        let asked = await until(3) { self.window(gone)?.attachedSheet != nil || NSApp.modalWindow != nil }
        await pause(0.4)
        check("quit: with a file gone, ⌘Q saves the other tab and asks about that one", asked && text(otherURL) == "Zother\n" && quits == 1,
              "asked \(asked) disk \(text(otherURL)?.debugDescription ?? "nil") quits \(quits)")
        post(characters: "\u{1B}", code: 53, [])
        let dismissed = await until(3) { self.window(gone)?.attachedSheet == nil && NSApp.modalWindow == nil }
        await pause(0.3)
        await drain()
        check("quit: Cancel keeps Plain running with that tab and its text, and makes no file",
              asked && dismissed && quits == 1 && documents.contains { $0 === gone } && gone.isDocumentEdited
                && gone.content.string == "Zgone\n" && !FileManager.default.fileExists(atPath: goneURL.path))
        await closeAll()

        let noteCheck = "quit: ⌘Q on an unedited tab with a note draft saves the note and quits"
        let source = "Keep this line.\n"
        let noteURL = write("quit/note-draft.md", source)
        guard let noteDocument = await open(noteURL), let noteWindow = window(noteDocument) else {
            check(noteCheck, false, "could not open the saved fixture")
            return
        }
        let view = textView(noteDocument)
        let selected = (source as NSString).range(of: "line.")
        view.arm(caret: selected.location)
        view.setSelectedRange(selected)
        await press("m", [.command, .option])
        var field: Notes.Field? {
            guard Notes.field?.isShown == true else { return nil }
            return Notes.field?.contentViewController as? Notes.Field
        }
        let openedForQuit = await until(2) { field?.input.window != nil && field?.input.window?.firstResponder === field?.input }
        let draft = "Draft for quit."
        if openedForQuit {
            await pause(0.3)
            await type(draft)
        }
        let fieldBeforeQuit = field?.input.string
        let textBeforeQuit = noteDocument.content.snapshot()
        let editedBeforeQuit = noteDocument.isDocumentEdited
        let onlyDocument = documents.count == 1
        let ready = openedForQuit && fieldBeforeQuit == draft && textBeforeQuit == source && !editedBeforeQuit && onlyDocument
        let beforeQuitDetail = "opened \(openedForQuit), field matches \(fieldBeforeQuit == draft), "
            + "field \(fieldBeforeQuit?.debugDescription ?? "nil"), expected field \(draft.debugDescription), "
            + "source matches \(textBeforeQuit == source), source \(textBeforeQuit.debugDescription), "
            + "edited before \(editedBeforeQuit), only document \(onlyDocument)"
        guard ready else {
            check(noteCheck, false, beforeQuitDetail)
            if field != nil { await press(.escape) }
            await closeAll()
            return
        }
        post(characters: "q", code: 12, [.command])
        let noteQuit = await until(3) { quits == 2 }
        let keptNote = "Keep this line.<!-- note: \"line.\": Draft for quit. -->\n"
        check(noteCheck, noteQuit && text(noteURL) == keptNote && noteWindow.attachedSheet == nil && NSApp.modalWindow == nil,
              beforeQuitDetail + ", quits \(quits), disk \(text(noteURL)?.debugDescription ?? "nil"), expected \(keptNote.debugDescription)")
        await closeAll()
    }

    // MARK: open from outside

    /// The real route of a ⌘-click in a terminal: `open -a` hands the file to the running app.
    func testOpenFromOutside() async {
        let first = write("outside/first.md", "first\n")
        let second = write("outside/second.md", "second\n")
        guard let bundle = Bundle.main.bundlePath.hasSuffix(".app") ? Bundle.main.bundlePath : nil else {
            check("open -a: runs from the app bundle", false, Bundle.main.bundlePath)
            return
        }
        await open(first)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-a", bundle, second.path]
        try? process.run()
        let arrived = await until(6) { self.document(at: second)?.editorController?.window?.isVisible == true }
        await drain()
        let windows = [first, second].compactMap { document(at: $0) }.compactMap { window($0) }
        check("open -a with Plain running: the file shows in a new tab of the same window, in front",
              arrived && windows.count == 2 && tabs(windows[0]).count == 2
                && frontTab(windows[0]) === windows[1] && NSApp.isActive,
              "arrived \(arrived) tabs \(tabs(windows.first).count) active \(NSApp.isActive)")
        // Only a copy started after this test is one it made. One that was running before is someone's
        // own Plain, with their tabs: it is neither counted nor quit.
        let started = NSRunningApplication.current.launchDate ?? .distantPast
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && ($0.launchDate ?? .distantPast) > started }
        check("open -a did not start a second Plain", others.isEmpty, "\(others.count) other instance(s)")
        others.forEach { $0.terminate() }
    }
}
