import AppKit
import PlainKit

/// `Plain --check-files`: everything about writing a file that needs no window and no keyboard.
/// It works only in a temp folder it creates and removes.
enum FileChecks {
    private static var passed = 0
    private static var failures: [String] = []
    private static var folder = FileManager.default.temporaryDirectory

    private static func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if ok {
            passed += 1
            print("PASS  \(name)")
        } else {
            failures.append(name)
            print("FAIL  \(name)  -- \(detail())")
        }
    }

    // MARK: Files

    @discardableResult
    private static func write(_ name: String, _ text: String) -> URL {
        let url = folder.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: Data(text.utf8))
        return url
    }

    private static func text(_ url: URL) -> String? {
        (try? Data(contentsOf: url)).flatMap { String(data: $0, encoding: .utf8) }
    }

    private static func listing(_ url: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)) ?? []).sorted()
    }

    private static func status(_ url: URL) -> (inode: UInt64, mode: UInt16)? {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return nil }
        return (st.st_ino, st.st_mode & 0o7777)
    }

    @discardableResult
    static func chmodTool(_ arguments: [String]) -> Int32 {
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/bin/chmod")
        tool.arguments = arguments
        try? tool.run()
        tool.waitUntilExit()
        return tool.terminationStatus
    }

    private static func replace(_ url: URL, with new: String, knowing seen: String) -> Error? {
        do {
            try FileCodec.writeAtomically(Data(new.utf8), to: url, replacing: .version(Data(seen.utf8)))
            return nil
        } catch {
            return error
        }
    }

    // MARK: Run

    static func run(_ arguments: [String]) -> Int32 {
        folder = FileCodec.resolve(FileManager.default.temporaryDirectory
            .appendingPathComponent("plain-filecheck-\(UUID().uuidString.prefix(8))"))
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        theWrite()
        metadata()
        theSeal()
        racingWriter()
        documents()
        reloads()
        noteReloadFocus()
        moves()
        yaml()
        waitNotices()

        for name in failures { print("FAILED: \(name)") }
        print("FILES: \(passed) passed, \(failures.count) failed")
        return failures.isEmpty ? 0 : 1
    }

    // MARK: The write

    /// The new file and the old one change places in one step, and the file that was replaced is
    /// compared afterwards. A version Plain has not seen is put back.
    private static func theWrite() {
        let target = write("swap/target.md", "seen\n")
        check("write: a file that holds the version Plain has seen is replaced, with no stray file",
              replace(target, with: "mine 1\n", knowing: "seen\n") == nil && text(target) == "mine 1\n"
                && listing(target) == ["target.md"], "\(listing(target))")

        // Another program wrote the file after Plain last read it. Plain still believes it holds "mine 1".
        try? Data("from an agent, never seen by Plain\n".utf8).write(to: target)
        chmod(target.path, 0o640)
        let unseen = status(target)
        let refusal = replace(target, with: "mine 2\n", knowing: "mine 1\n")
        check("write: a version Plain has not seen is never replaced",
              refusal != nil && text(target) == "from an agent, never seen by Plain\n",
              "error \(String(describing: refusal)) content \(String(describing: text(target)))")
        check("write: it is the very same file that is back in place, with its mode, and no stray file is left",
              status(target)?.inode == unseen?.inode && status(target)?.mode == 0o640 && listing(target) == ["target.md"],
              "\(String(describing: status(target))) was \(String(describing: unseen)) \(listing(target))")

        unlink(target.path)
        check("write: a file that was deleted is written again",
              replace(target, with: "mine 3\n", knowing: "seen\n") == nil && text(target) == "mine 3\n" && listing(target) == ["target.md"])

        let picked = (try? FileCodec.writeAtomically(Data("mine 4\n".utf8), to: target, replacing: .anything)) != nil
        check("write: Save As replaces the file the user picked, whatever it holds",
              picked && text(target) == "mine 4\n" && listing(target) == ["target.md"])

        // Through a symlink: the file it points to is written, the link stays a link.
        let real = write("link/sub/real.md", "real\n")
        chmod(real.path, 0o600)
        let link = folder.appendingPathComponent("link/link.md")
        try? FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "sub/real.md")
        let throughLink = replace(link, with: "through the link\n", knowing: "real\n")
        var st = stat()
        let stillLink = lstat(link.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK
        check("write through a symlink: the link stays a link, the real file is written and keeps its mode",
              throughLink == nil && stillLink && text(real) == "through the link\n" && status(real)?.mode == 0o600,
              "error \(String(describing: throughLink)) link \(stillLink) mode \(String(status(real)?.mode ?? 0, radix: 8))")

        // What cannot be written is refused, and stays as it was.
        let readOnly = write("refused/readonly.md", "read only\n")
        chmod(readOnly.path, 0o444)
        check("write: a read-only file is refused and unchanged",
              replace(readOnly, with: "no\n", knowing: "read only\n") != nil && text(readOnly) == "read only\n"
                && status(readOnly)?.mode == 0o444 && listing(readOnly) == ["readonly.md"])
        chmod(readOnly.path, 0o644)

        let locked = write("lockedfolder/keep.md", "keep\n")
        chmod(locked.deletingLastPathComponent().path, 0o555)
        let inLocked = replace(locked, with: "no\n", knowing: "keep\n")
        chmod(locked.deletingLastPathComponent().path, 0o755)
        check("write: a file in a folder that cannot be written is refused and unchanged",
              inLocked != nil && text(locked) == "keep\n" && listing(locked) == ["keep.md"])
    }

    // MARK: Permissions, attributes, access lists

    private static func metadata() {
        // What can be carried over is.
        let carried = write("acl/carried.md", "carried\n")
        chmod(carried.path, 0o640)
        setxattr(carried.path, "user.plain.note", "kept", 4, 0, 0)
        chmodTool(["+a", "everyone allow read", carried.path])
        func state() -> String {
            var value = [UInt8](repeating: 0, count: 16)
            let size = getxattr(carried.path, "user.plain.note", &value, value.count, 0, 0)
            let note = size > 0 ? String(decoding: value[..<size], as: UTF8.self) : "none"
            var entries = -1
            if let list = acl_get_link_np(carried.path, ACL_TYPE_EXTENDED) {
                entries = 0
                var entry: acl_entry_t?
                var which = ACL_FIRST_ENTRY.rawValue
                while acl_get_entry(list, which, &entry) == 0 {
                    entries += 1
                    which = ACL_NEXT_ENTRY.rawValue
                }
                acl_free(UnsafeMutableRawPointer(list))
            }
            return "mode \(String(status(carried)?.mode ?? 0, radix: 8)) note \(note) entries \(entries)"
        }
        let before = state()
        check("a save keeps the mode, the extended attributes and the access list",
              replace(carried, with: "changed\n", knowing: "carried\n") == nil && text(carried) == "changed\n"
                && before == "mode 640 note kept entries 1" && state() == before, "before \(before) after \(state())")
        chmodTool(["-N", carried.path])

        // An access list that cannot be read cannot be carried over: the file is not replaced.
        let restricted = write("acl2/restricted.md", "restricted\n")
        chmodTool(["+a", "everyone deny readsecurity", restricted.path])
        func denied() -> Bool {
            errno = 0
            if let list = acl_get_link_np(restricted.path, ACL_TYPE_EXTENDED) {
                acl_free(UnsafeMutableRawPointer(list))
                return false
            }
            return errno == EACCES
        }
        let wasDenied = denied()
        check("a file whose access list cannot be read is not replaced, and keeps the list",
              wasDenied && replace(restricted, with: "no\n", knowing: "restricted\n") != nil
                && text(restricted) == "restricted\n" && denied() && listing(restricted) == ["restricted.md"],
              "denied before \(wasDenied) after \(denied()) \(listing(restricted))")
        chmodTool(["-N", restricted.path])

        // Another program tightens the permissions while the save is being prepared, without
        // changing a byte. The save must not put the old permissions back.
        let tightened = write("acl4/private.md", "private\n")
        chmod(tightened.path, 0o644)
        FileCodec.beforeSwap = { chmod(tightened.path, 0o600) }
        let duringTightening = replace(tightened, with: "mine\n", knowing: "private\n")
        FileCodec.beforeSwap = nil
        check("a mode changed while the save is prepared is not undone: the save fails, the file keeps its bytes and the new mode",
              duringTightening != nil && text(tightened) == "private\n" && status(tightened)?.mode == 0o600
                && listing(tightened) == ["private.md"],
              "error \(String(describing: duringTightening)) mode \(String(status(tightened)?.mode ?? 0, radix: 8)) \(listing(tightened))")
        check("the next save goes through and keeps the tightened mode",
              replace(tightened, with: "mine\n", knowing: "private\n") == nil && text(tightened) == "mine\n"
                && status(tightened)?.mode == 0o600, "mode \(String(status(tightened)?.mode ?? 0, radix: 8))")

        let listed = write("acl5/listed.md", "listed\n")
        FileCodec.beforeSwap = { chmodTool(["+a", "everyone deny writeattr", listed.path]) }
        let duringListing = replace(listed, with: "mine\n", knowing: "listed\n")
        FileCodec.beforeSwap = nil
        var entries = 0
        if let list = acl_get_file(listed.path, ACL_TYPE_EXTENDED) {
            var entry: acl_entry_t?
            var which = ACL_FIRST_ENTRY.rawValue
            while acl_get_entry(list, which, &entry) == 0 {
                entries += 1
                which = ACL_NEXT_ENTRY.rawValue
            }
            acl_free(UnsafeMutableRawPointer(list))
        }
        check("an access list added while the save is prepared is not dropped: the save fails and the file keeps it",
              duringListing != nil && text(listed) == "listed\n" && entries == 1 && listing(listed) == ["listed.md"],
              "error \(String(describing: duringListing)) entries \(entries) \(listing(listed))")
        chmodTool(["-N", listed.path])

        // The same for an extended attribute changed while the save is being prepared.
        let tagged = write("attr/tagged.md", "tagged\n")
        setxattr(tagged.path, "user.plain.note", "old", 3, 0, 0)
        func note() -> String {
            var value = [UInt8](repeating: 0, count: 16)
            let size = getxattr(tagged.path, "user.plain.note", &value, value.count, 0, 0)
            return size > 0 ? String(decoding: value[..<size], as: UTF8.self) : "none"
        }
        FileCodec.beforeSwap = { setxattr(tagged.path, "user.plain.note", "new", 3, 0, 0) }
        let duringTagging = replace(tagged, with: "mine\n", knowing: "tagged\n")
        FileCodec.beforeSwap = nil
        check("an attribute changed while the save is prepared is not undone: the save fails, the file keeps its bytes and the new value",
              duringTagging != nil && text(tagged) == "tagged\n" && note() == "new" && listing(tagged) == ["tagged.md"],
              "error \(String(describing: duringTagging)) note \(note()) \(listing(tagged))")
        check("the next save goes through and keeps the new value",
              replace(tagged, with: "mine\n", knowing: "tagged\n") == nil && text(tagged) == "mine\n" && note() == "new",
              "note \(note())")

        // Another program puts a link in the file's place, to a file with the same bytes.
        let swapped = write("link2/swapped.md", "same\n")
        let elsewhere = write("link2/elsewhere.md", "same\n")
        FileCodec.beforeSwap = {
            unlink(swapped.path)
            symlink("elsewhere.md", swapped.path)
        }
        let duringLinking = replace(swapped, with: "mine\n", knowing: "same\n")
        FileCodec.beforeSwap = nil
        var linkStatus = stat()
        let isLink = lstat(swapped.path, &linkStatus) == 0 && (linkStatus.st_mode & S_IFMT) == S_IFLNK
        check("a file that became a link while the save is prepared is not replaced: the link stays",
              duringLinking != nil && isLink && text(elsewhere) == "same\n"
                && listing(swapped) == ["elsewhere.md", "swapped.md"],
              "error \(String(describing: duringLinking)) link \(isLink) \(listing(swapped))")

        // Another program replaces the file right after the swap, with a new file of its own mode.
        // That is its own later write: it stays at the path, and Plain's save did happen.
        let overtaken = write("late/overtaken.md", "seen\n")
        FileCodec.afterSwap = {
            let new = overtaken.deletingLastPathComponent().appendingPathComponent("their-new-file").path
            FileManager.default.createFile(atPath: new, contents: Data("theirs\n".utf8),
                                           attributes: [.posixPermissions: 0o600])
            rename(new, overtaken.path)
        }
        let whileOvertaken = replace(overtaken, with: "mine\n", knowing: "seen\n")
        FileCodec.afterSwap = nil
        check("a file replaced by another program right after the swap keeps that program's version, and nothing is left over",
              whileOvertaken == nil && text(overtaken) == "theirs\n" && status(overtaken)?.mode == 0o600
                && listing(overtaken) == ["overtaken.md"],
              "error \(String(describing: whileOvertaken)) disk \((text(overtaken) ?? "?").debugDescription) \(listing(overtaken))")

        // An access list that forbids replacing the file.
        let pinned = write("acl3/pinned.md", "pinned\n")
        chmodTool(["+a", "everyone deny delete", pinned.path])
        check("a file that may not be deleted is not replaced, and no stray file is left",
              replace(pinned, with: "no\n", knowing: "pinned\n") != nil && text(pinned) == "pinned\n"
                && listing(pinned) == ["pinned.md"], "\(listing(pinned))")
        chmodTool(["-N", pinned.path])
    }

    // MARK: The sealed folder

    /// The path the system gives for an open file.
    private static func pathOf(_ fd: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        return fcntl(fd, F_GETPATH, &buffer) == 0 ? String(cString: buffer) : ""
    }

    /// What a program can try at a path it was given: Foundation's atomic write, a new file
    /// renamed onto it, a write in place. Returns the ways that went through.
    private static func intrusions(at path: String, from folder: URL) -> [String] {
        var through: [String] = []
        if (try? Data("theirs\n".utf8).write(to: URL(fileURLWithPath: path), options: .atomic)) != nil {
            through.append("atomic write")
        }
        let new = folder.appendingPathComponent("their-new-file").path
        FileManager.default.createFile(atPath: new, contents: Data("theirs\n".utf8))
        if rename(new, path) == 0 { through.append("rename") }
        let fd = Darwin.open(path, O_WRONLY | O_TRUNC)
        if fd >= 0 {
            through.append("write in place")
            close(fd)
        }
        return through
    }

    private static func isSetAside(_ error: Error?) -> Bool {
        if case .setAside? = error as? PlainError { return true }
        return false
    }

    /// For an instant the file that a save replaces has another name. A program that opened the
    /// file before the save and asks the system for its path gets that name. These checks do
    /// what such a program does, at the moments where it could do harm.
    private static func theSeal() {
        let target = write("seal/target.md", "seen\n")
        let folder = target.deletingLastPathComponent()
        let theirNewFile = folder.appendingPathComponent("their-new-file")

        // Right after the two files changed places.
        var handle = Darwin.open(target.path, O_RDONLY)
        var given = "", through = ["the hook did not run"], entered = true
        FileCodec.afterSwap = {
            given = pathOf(handle)
            through = intrusions(at: given, from: folder)
            let seal = listing(target).first { $0.contains(".kept-by-plain-") } ?? "missing"
            entered = (try? FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent(seal).path)) != nil
        }
        var error = replace(target, with: "mine 1\n", knowing: "seen\n")
        FileCodec.afterSwap = nil
        check("seal: right after the swap, a program that was given the replaced file's path can write nothing there, "
              + "and cannot look into the folder",
              error == nil && given.contains(".kept-by-plain-") && through.isEmpty && !entered
                && text(target) == "mine 1\n" && text(theirNewFile) == "theirs\n"
                && listing(target) == ["target.md", "their-new-file"],
              "error \(String(describing: error)) path \(given) went through \(through) entered \(entered) \(listing(target))")

        // After the save: the path it was given leads nowhere, and so does the one it is given now.
        through = intrusions(at: given, from: folder) + intrusions(at: pathOf(handle), from: folder)
        check("seal: after the save, the path it was given leads nowhere: its write fails and leaves nothing",
              through.isEmpty && text(target) == "mine 1\n" && listing(target) == ["target.md", "their-new-file"],
              "went through \(through) \(listing(target))")
        close(handle)

        // While the seal is taken away: the folder is being opened and removed.
        handle = Darwin.open(target.path, O_RDONLY)
        through = ["the hook did not run"]
        var givenLate = ""
        FileCodec.afterSwap = { given = pathOf(handle) }
        FileCodec.whileRemoving = {
            givenLate = pathOf(handle)
            through = intrusions(at: given, from: folder) + intrusions(at: givenLate, from: folder)
        }
        error = replace(target, with: "mine 1\n", knowing: "mine 1\n")
        FileCodec.afterSwap = nil
        FileCodec.whileRemoving = nil
        close(handle)
        check("seal: while the folder is taken away, nothing can be written under the paths that were given",
              error == nil && through.isEmpty && text(target) == "mine 1\n" && text(theirNewFile) == "theirs\n"
                && listing(target) == ["target.md", "their-new-file"],
              "error \(String(describing: error)) went through \(through) paths \(given) and \(givenLate) \(listing(target))")

        // Right before the replaced file is deleted: the moment where a version put under its
        // name would be deleted with it.
        handle = Darwin.open(target.path, O_RDONLY)
        through = ["the hook did not run"]
        FileCodec.beforeCleanup = { through = intrusions(at: pathOf(handle), from: folder) }
        error = replace(target, with: "mine 2\n", knowing: "mine 1\n")
        FileCodec.beforeCleanup = nil
        close(handle)
        check("seal: right before the replaced file is deleted, nothing can be put under its name, "
              + "and the other program's file is untouched",
              error == nil && through.isEmpty && text(target) == "mine 2\n" && text(theirNewFile) == "theirs\n"
                && listing(target) == ["target.md", "their-new-file"],
              "error \(String(describing: error)) went through \(through) \(listing(target))")
        unlink(theirNewFile.path)

        // A version that is not the one Plain had seen, and that cannot be put back: a program
        // holding the file open wrote into it, and the folder stopped accepting changes.
        // The file has a name made to break out of a shell command: the error message gives a
        // command to type, and it must do what it says and nothing else.
        let stuckName = "it'; touch INJECTED; #.md"
        let stuck = write("seal2/" + stuckName, "seen\n")
        let stuckFolder = stuck.deletingLastPathComponent()
        handle = Darwin.open(stuck.path, O_RDWR)
        FileCodec.afterSwap = {
            pwrite(handle, "X", 1, 0)
            chmod(stuckFolder.path, 0o555)
        }
        error = replace(stuck, with: "mine\n", knowing: "seen\n")
        FileCodec.afterSwap = nil
        chmod(stuckFolder.path, 0o755)
        close(handle)
        var kept = listing(stuck).filter { $0 != stuckName }
        var locked = kept.count == 1
            && (try? FileManager.default.contentsOfDirectory(atPath: stuckFolder.appendingPathComponent(kept[0]).path)) == nil
        check("seal: a version that cannot be put back is not deleted: it stays in the folder, locked, and the error says so",
              isSetAside(error) && text(stuck) == "mine\n" && locked,
              "error \(String(describing: error)) disk \(String(describing: text(stuck))) next to it \(kept) locked \(locked)")

        // The command of the message is run as the user would type it, in the folder of the file.
        let advice = (error as? LocalizedError)?.recoverySuggestion ?? ""
        let command = advice.components(separatedBy: "type in Terminal: ").last ?? ""
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", command]
        shell.currentDirectoryURL = stuckFolder
        try? shell.run()
        shell.waitUntilExit()
        var keptText = kept.count == 1 ? text(stuckFolder.appendingPathComponent(kept[0] + "/kept/" + stuckName)) : nil
        let home = stuckFolder.deletingLastPathComponent()
        let injected = [stuckFolder, home].contains { FileManager.default.fileExists(atPath: $0.appendingPathComponent("INJECTED").path) }
        check("seal: the command of that message opens the folder, and does nothing else, even for a file name "
              + "written to break out of the command",
              command.hasPrefix("chmod u+rwx '") && shell.terminationStatus == 0 && keptText == "Xeen\n" && !injected
                && listing(stuck).sorted() == ([stuckName] + kept).sorted(),
              "command \(command.debugDescription) exit \(shell.terminationStatus) kept \(String(describing: keptText)) injected \(injected) \(listing(stuck))")

        // The same, with a third program that writes the file while the first version is being
        // put back, by rename or in place: both of their versions exist afterwards.
        for inPlace in [false, true] {
            let crowded = write("seal3-\(inPlace)/crowded.md", "seen\n")
            let crowdedFolder = crowded.deletingLastPathComponent()
            handle = Darwin.open(crowded.path, O_RDWR)
            FileCodec.afterSwap = {
                pwrite(handle, "X", 1, 0)
                if inPlace {
                    try? Data("theirs\n".utf8).write(to: crowded)
                } else {
                    let new = crowdedFolder.appendingPathComponent("their-new-file").path
                    FileManager.default.createFile(atPath: new, contents: Data("theirs\n".utf8))
                    rename(new, crowded.path)
                }
            }
            error = replace(crowded, with: "mine\n", knowing: "seen\n")
            FileCodec.afterSwap = nil
            close(handle)
            kept = listing(crowded).filter { $0 != "crowded.md" }
            locked = kept.count == 1
                && (try? FileManager.default.contentsOfDirectory(atPath: crowdedFolder.appendingPathComponent(kept[0]).path)) == nil
            if kept.count == 1 { chmod(crowdedFolder.appendingPathComponent(kept[0]).path, 0o700) }
            keptText = kept.count == 1 ? text(crowdedFolder.appendingPathComponent(kept[0] + "/kept/crowded.md")) : nil
            check("seal: two other programs writing during one save, the second \(inPlace ? "in place" : "by rename"): "
                  + "neither version is deleted, one is at the path, the other in the locked folder",
                  isSetAside(error) && text(crowded) == "Xeen\n" && locked && keptText == "theirs\n",
                  "error \(String(describing: error)) disk \(String(describing: text(crowded))) next to it \(kept) locked \(locked) kept \(String(describing: keptText))")
        }

        // A folder whose access list is inherited by what is made in it. The new file is made
        // in the seal, not in the folder: it must still end up with the list the old file had.
        for (index, flags) in ["file_inherit", "file_inherit,directory_inherit"].enumerated() {
            let home = folder.deletingLastPathComponent().appendingPathComponent("inherit\(index)")
            try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            chmodTool(["+a", "everyone allow readattr,\(flags)", home.path])
            let born = home.appendingPathComponent("born-here.md")
            FileManager.default.createFile(atPath: born.path, contents: Data("seen\n".utf8))
            let moved = folder.appendingPathComponent("moved-in.md")
            FileManager.default.createFile(atPath: moved.path, contents: Data("seen\n".utf8))
            let movedIn = home.appendingPathComponent("moved-in.md")
            rename(moved.path, movedIn.path)
            func list(_ url: URL) -> String {
                guard let list = acl_get_file(url.path, ACL_TYPE_EXTENDED) else { return "none" }
                defer { acl_free(UnsafeMutableRawPointer(list)) }
                guard let text = acl_to_text(list, nil) else { return "unreadable" }
                defer { acl_free(text) }
                return String(cString: text)
            }
            let bornBefore = list(born), movedBefore = list(movedIn)
            let bornError = replace(born, with: "mine\n", knowing: "seen\n")
            let movedError = replace(movedIn, with: "mine\n", knowing: "seen\n")
            check("a folder that hands its access list down (\(flags)): a save keeps the list of a file made there, "
                  + "gives none to a file that had none, and leaves nothing behind",
                  bornError == nil && movedError == nil && bornBefore != "none" && movedBefore == "none"
                    && list(born) == bornBefore && list(movedIn) == "none" && text(born) == "mine\n" && text(movedIn) == "mine\n"
                    && listing(born) == ["born-here.md", "moved-in.md"],
                  "errors \(String(describing: bornError)) \(String(describing: movedError)) born \(bornBefore.debugDescription) -> \(list(born).debugDescription) moved \(movedBefore) -> \(list(movedIn)) \(listing(born))")
            chmodTool(["-N", home.path])
        }
    }

    // MARK: A program writing at the same moment

    /// Saves many times while another thread writes the same file, in one of three ways.
    /// Whenever Plain refuses, the other program's bytes are on disk. Whenever Plain writes, the
    /// disk holds the other program's bytes if it wrote after, or Plain's if the other program
    /// was refused by the system and told so. Nothing is ever left next to the file.
    private static func racingWriter() {
        let target = write("race/target.md", "start\n")
        let folder = target.deletingLastPathComponent()
        var broken: [String] = []
        var wrote = 0, refused = 0, turnedAway = 0
        let other = DispatchQueue(label: "plain.filecheck.other-writer")
        let rounds = 1200
        for round in 0..<rounds {
            let base = "base \(round)\n", mine = "mine \(round)\n", theirs = "theirs \(round)\n"
            try? Data(base.utf8).write(to: target)
            chmod(target.path, 0o644)
            // The other program writes once, in one of three ways.
            let way = round % 3
            let racing = DispatchGroup()
            var otherFailed = false
            other.async(group: racing) {
                usleep(UInt32.random(in: 0..<150))
                switch way {
                case 0: // in place
                    do { try Data(theirs.utf8).write(to: target) } catch { otherFailed = true }
                case 1: // a new file renamed over the old one
                    // Private, as a program that makes its new file with mkstemp leaves it.
                    let new = folder.appendingPathComponent("their-new-file").path
                    FileManager.default.createFile(atPath: new, contents: Data(theirs.utf8),
                                                   attributes: [.posixPermissions: 0o600])
                    if rename(new, target.path) != 0 { otherFailed = true }
                default: // Foundation's atomic write, which asks the system for the file's full path first
                    do { try Data(theirs.utf8).write(to: target, options: .atomic) } catch { otherFailed = true }
                }
            }
            usleep(UInt32.random(in: 0..<(way == 2 ? 300 : 80)))
            let didWrite = replace(target, with: mine, knowing: base) == nil
            racing.wait()
            if didWrite { wrote += 1 } else { refused += 1 }
            let final = text(target) ?? "<none>"
            let others = listing(target).filter { $0 != "target.md" }
            // The other program finishes last: Plain refused, or wrote before it. So its version
            // must be the one at the path, with nothing left next to it.
            if !otherFailed && final == theirs && others.isEmpty { continue }
            // Or Foundation's atomic write asked for the file's path at the very instant of the
            // swap and was given a path into the seal. The system refused its write and it got
            // an error: Plain's version stays, and nothing is left anywhere.
            if way == 2, otherFailed, didWrite, final == mine, others.isEmpty {
                turnedAway += 1
                continue
            }
            broken.append("round \(round), way \(way): \(didWrite ? "wrote" : "refused"), other program \(otherFailed ? "got an error" : "reported success"), disk \(final.debugDescription), also there \(others)")
            for name in others {
                chmod(folder.appendingPathComponent(name).path, 0o700)
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
        }
        check("write, \(rounds) times against a program writing at the same moment, in place, by rename and with "
              + "Foundation's atomic write: no version is lost, none lands next to the file "
              + "(Plain wrote \(wrote) times, refused \(refused) times)",
              broken.isEmpty, "\(broken.count) rounds, first \(broken.prefix(3))")
        print("NOTE  in \(turnedAway) of \(rounds / 3) rounds, Foundation's atomic write hit the instant of the swap: "
              + "the system refused it with an error, and the path kept what Plain wrote")
    }

    // MARK: Through a document

    /// The same through `Document`, the way a save reaches the write, minus the dialogs.
    private static func save(_ document: Document, as operation: NSDocument.SaveOperationType = .saveOperation,
                             to url: URL? = nil) -> Error? {
        guard let destination = url ?? document.fileURL else { return CocoaError(.fileNoSuchFile) }
        var outcome: Error??
        document.save(to: destination, ofType: document.fileType ?? DocumentController.markdownType, for: operation) { outcome = .some($0) }
        let deadline = Date().addingTimeInterval(3)
        while outcome == nil && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        return outcome ?? CocoaError(.fileWriteUnknown)
    }

    private static func open(_ url: URL) -> Document? {
        try? Document(contentsOf: url, ofType: DocumentController.markdownType)
    }

    private static func edit(_ document: Document, insert text: String, at location: Int) {
        document.content.storage.replaceCharacters(in: NSRange(location: location, length: 0), with: text)
    }

    private static func spin(_ seconds: TimeInterval, until done: () -> Bool = { false }) {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    }

    /// Two rewrites close together: the first is still being read when the second is reported.
    /// The second is the one that must be shown.
    private static func reloads() {
        let url = write("reload/notes.md", "as opened\n")
        guard let document = open(url) else {
            check("reload: opens", false)
            return
        }
        let quiet = Document.settleTime
        Document.settleTime = 0.02
        defer {
            Document.settleTime = quiet
            Document.afterRead = nil
        }
        // The first read is held back, with the first rewrite in hand, until the second rewrite
        // is on disk and reported.
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        var isFirst = true // touched on the read queue only
        Document.afterRead = { read in
            // Other documents of these checks are still open and read their own files.
            guard isFirst, read.lastPathComponent == url.lastPathComponent else { return }
            isFirst = false
            entered.signal()
            _ = release.wait(timeout: .now() + 5)
        }
        try? Data("first rewrite\n".utf8).write(to: url)
        var held = false
        spin(3) {
            held = held || entered.wait(timeout: .now()) == .success
            return held
        }
        try? Data("second rewrite\n".utf8).write(to: url)
        spin(0.3) // the second report is noticed, and its own read waits behind the first
        release.signal()
        spin(3) { document.content.string == "second rewrite\n" && !document.isReloadPending }
        check("reload: a rewrite reported while an earlier one is still being read is the one shown",
              held && document.content.string == "second rewrite\n" && !document.isDocumentEdited && !document.isReloadPending,
              "held \(held) text \(document.content.string.debugDescription) pending \(document.isReloadPending)")
        document.close()
    }

    /// A real margin editor and disk watcher, in windows that are never shown.
    private static func noteReloadFocus() {
        MainActor.assumeIsolated {
            let source = "First <!-- note: same words -->\n\nSecond <!-- note: same words -->\n\nEnd\n"
            let url = write("reload/note-focus.md", source)
            guard let document = open(url),
                  let defaults = UserDefaults(suiteName: "PlainNoteFocusCheck.\(UUID().uuidString)") else {
                check("note reload: opens", false)
                return
            }
            let wasShown = Notes.marginShown
            defaults.set(true, forKey: "PlainShowNotesInMargin")
            Notes.restoreMargin(from: defaults)
            let controller = EditorWindowController(content: document.content)
            document.addWindowController(controller)
            let other = PlainEditorView(frame: NSRect(x: 0, y: 0, width: 1200, height: 700))
            let otherWindow = NSWindow(contentRect: other.frame, styleMask: [.titled], backing: .buffered, defer: true)
            otherWindow.contentView = other
            defer {
                controller.textView.noteMarks.margin.field?.textView(controller.textView, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
                defaults.set(wasShown, forKey: "PlainShowNotesInMargin")
                Notes.restoreMargin(from: defaults)
                document.close()
                otherWindow.close()
            }
            controller.window?.setContentSize(NSSize(width: 1200, height: 700))
            controller.window?.contentView?.layoutSubtreeIfNeeded()
            let view = controller.textView
            controller.editor.layoutManager.ensureLayout(for: controller.editor.container)
            guard let note = document.content.styledNotes().first else { return }
            view.setSelectedRange(NSRange(location: 2, length: 3))
            view.editNote(note, at: .zero)
            guard let field = view.noteMarks.margin.field else {
                check("note reload: margin field opens offscreen", false)
                return
            }
            field.input.string = "my unfinished draft"
            field.input.setSelectedRange(NSRange(location: 3, length: 4))
            other.text = "Working in the other document\n"
            otherWindow.makeFirstResponder(other.textView)
            other.textView.setSelectedRange(NSRange(location: 5, length: 6))
            let key = NSApp.keyWindow, responder = controller.window?.firstResponder
            let selection = view.selectedRanges, draftSelection = field.input.selectedRanges
            let otherSelection = other.textView.selectedRanges
            let rewritten = "Second <!-- note: same words -->\n\nEnd changed on disk\n"
            try? Data(rewritten.utf8).write(to: url, options: .atomic)
            document.fileMayHaveChanged()
            spin(3) { document.content.string == rewritten && !document.isReloadPending }
            NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: controller.editor.contentView)
            spin(0.2)
            check("note reload: disk text loads without committing or redirecting the draft", document.content.string == rewritten
                  && view.noteMarks.margin.field === field && field.input.string == "my unfinished draft", document.content.string.debugDescription)
            check("note reload: responders and selections stay put", NSApp.keyWindow === key
                  && controller.window?.firstResponder === responder && view.selectedRanges == selection
                  && field.input.selectedRanges == draftSelection && otherWindow.firstResponder === other.textView
                  && other.textView.selectedRanges == otherSelection)
            // A removed note must never resolve to the surviving identically worded note.
            _ = field.textView(field.input, doCommandBy: #selector(NSResponder.insertNewline(_:)))
            check("note reload: a removed target keeps its draft instead of editing its twin", view.noteMarks.margin.field === field
                  && document.content.string == rewritten && field.input.string == "my unfinished draft")
            _ = field.textView(field.input, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
            guard let surviving = document.content.styledNotes().first else { return }
            view.editNote(surviving, at: .zero)
            guard let survivingField = view.noteMarks.margin.field else { return }
            survivingField.input.string = "kept draft"
            let shifted = "Agent header\n\n" + rewritten
            try? Data(shifted.utf8).write(to: url, options: .atomic)
            document.fileMayHaveChanged()
            spin(3) { document.content.string == shifted && !document.isReloadPending }
            NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: controller.editor.contentView)
            spin(0.2)
            check("note reload: an unchanged unique note keeps its open draft after moving",
                  view.noteMarks.margin.field === survivingField && survivingField.input.string == "kept draft")
            _ = survivingField.textView(survivingField.input, doCommandBy: #selector(NSResponder.insertNewline(_:)))
            check("note reload: Return still edits that same note after a rewrite",
                  document.content.string == shifted.replacingOccurrences(of: "same words", with: "kept draft"))
        }
    }

    private static func documents() {
        let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
        let cases: [(String, [UInt8], Int, [UInt8])] = [
            ("a byte order mark", bom + Array("# T\n".utf8), 0, bom + Array("Z# T\n".utf8)),
            ("Windows line endings", Array("one\r\ntwo\r\n".utf8), 3, Array("oneZ\r\ntwo\r\n".utf8)),
            ("no final newline", Array("no newline".utf8), 10, Array("no newlineZ".utf8)),
            ("accents stored as two characters", Array("Cafe\u{301} vu\n".utf8), 5, Array("Cafe\u{301}Z vu\n".utf8)),
            ("an empty file", [], 0, Array("Z".utf8)),
        ]
        for (index, test) in cases.enumerated() {
            let url = folder.appendingPathComponent("doc/case\(index).md")
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: Data(test.1))
            guard let document = open(url) else {
                check("document, \(test.0): opens", false)
                continue
            }
            let unchanged = save(document) == nil && (try? Data(contentsOf: url)).map(Array.init) == test.1
            edit(document, insert: "Z", at: test.2)
            let edited = save(document) == nil && (try? Data(contentsOf: url)).map(Array.init) == test.3
            check("document, \(test.0): open then save changes no byte, an edit then save changes only that byte",
                  unchanged && edited, "unchanged \(unchanged) edited \(edited)")
        }

        // A version on disk that the document has not seen.
        let url = write("doc2/notes.md", "one\n")
        guard let document = open(url) else {
            check("document: opens", false)
            return
        }
        edit(document, insert: "Z", at: 0)
        try? Data("from an agent\n".utf8).write(to: url)
        let refused = save(document)
        check("document: a save does not replace a version it has not seen, and says so",
              refused != nil && text(url) == "from an agent\n" && document.content.string == "Zone\n" && listing(url) == ["notes.md"],
              "error \(String(describing: refused)) disk \(String(describing: text(url)))")

        // The same bytes written again by someone else are the version it has seen.
        try? Data("one\n".utf8).write(to: url, options: .atomic)
        check("document: the same bytes written again by another program do not block the save",
              save(document) == nil && text(url) == "Zone\n")
        // And the save it just made is the version it knows now.
        edit(document, insert: "Y", at: 0)
        check("document: a second save right after goes through", save(document) == nil && text(url) == "YZone\n")

        // Deleted, then saved: written again.
        unlink(url.path)
        edit(document, insert: "X", at: 0)
        check("document: a save after the file was deleted writes it again", save(document) == nil && text(url) == "XYZone\n")

        // Save As to a new name, and over another file.
        let copy = url.deletingLastPathComponent().appendingPathComponent("copy.md")
        check("document: Save As to a new name", save(document, as: .saveAsOperation, to: copy) == nil && text(copy) == "XYZone\n"
            && text(url) == "XYZone\n")
        let other = write("doc2/other.md", "something else\n")
        check("document: Save As over a file the user picked", save(document, as: .saveAsOperation, to: other) == nil
            && text(other) == "XYZone\n")
        edit(document, insert: "W", at: 0)
        check("document: after Save As, a plain save goes to the new file and knows its version",
              save(document) == nil && text(other) == "WXYZone\n" && text(url) == "XYZone\n")

        // Not UTF-8: refused at the door.
        let latin = folder.appendingPathComponent("doc2/latin1.md")
        FileManager.default.createFile(atPath: latin.path, contents: Data(Array("caf".utf8) + [0xE9, 0x0A]))
        check("document: a file that is not UTF-8 does not open", open(latin) == nil)
    }

    // MARK: Files that move

    /// Save, as ⌘S makes it, with no dialog in the way: through `save(withDelegate:)`.
    private static func saveAsMenu(_ document: Document) -> Bool {
        document.save(withDelegate: nil, didSave: nil, contextInfo: nil)
        spin(3) { !document.isDocumentEdited }
        return !document.isDocumentEdited
    }

    /// A move the way Finder makes one: through file coordination, which tells the open document.
    private static func coordinatedMove(_ url: URL, to destination: URL) {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var error: NSError?
        coordinator.coordinate(writingItemAt: url, options: .forMoving, writingItemAt: destination,
                               options: .forReplacing, error: &error) { from, to in
            coordinator.item(at: from, willMoveTo: to)
            if (try? FileManager.default.moveItem(at: from, to: to)) != nil { coordinator.item(at: from, didMoveTo: to) }
        }
    }

    /// An edit typed in the window: the document is marked as edited.
    private static func type(_ document: Document, _ text: String) {
        edit(document, insert: text, at: 0)
        document.updateChangeCount(.changeDone)
    }

    private static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private static func at(_ document: Document) -> String? { document.fileURL.map { FileCodec.resolve($0).path } }

    /// A file renamed or moved while open, in Terminal or by an agent, is followed by its identity.
    /// A rename over it, a swap into its place, a delete and a move to the Trash are not moves.
    private static func moves() {
        let quiet = Document.settleTime
        Document.settleTime = 0.02
        defer { Document.settleTime = quiet }

        func opened(_ name: String, _ text: String) -> (URL, Document)? {
            let url = write(name, text)
            guard let document = open(url) else {
                check("move, \(name): opens", false)
                return nil
            }
            return (url, document)
        }

        // Renamed in place, then moved to another folder, with no unsaved edits.
        if let (url, document) = opened("move/a/notes.md", "one\n") {
            let renamed = url.deletingLastPathComponent().appendingPathComponent("renamed.md")
            rename(url.path, renamed.path)
            spin(2) { at(document) == renamed.path }
            check("move: a file renamed in place is followed, its name is the new one",
                  at(document) == renamed.path && document.fileURL?.lastPathComponent == "renamed.md" && document.content.string == "one\n"
                    && !document.isDocumentEdited, "at \(at(document) ?? "nil") name \(document.displayName ?? "")")
            type(document, "Z")
            check("move: a save then writes at the new place, and nothing at the old one",
                  saveAsMenu(document) && text(renamed) == "Zone\n" && !exists(url))
            spin(0.2)
            check("move: Plain's own save is not taken for a move", at(document) == renamed.path)

            let other = folder.appendingPathComponent("move/b/elsewhere.md")
            try? FileManager.default.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
            rename(renamed.path, other.path)
            spin(2) { at(document) == other.path }
            check("move: a file moved to another folder is followed", at(document) == other.path)
            try? Data("from an agent\n".utf8).write(to: other)
            spin(2) { document.content.string == "from an agent\n" }
            check("move: after it, a rewrite at the new place reloads",
                  document.content.string == "from an agent\n" && !document.isDocumentEdited)
            document.close()
        }

        // Moved with unsaved edits, then saved.
        if let (url, document) = opened("move/c/draft.md", "draft\n") {
            type(document, "E")
            let moved = url.deletingLastPathComponent().appendingPathComponent("draft-moved.md")
            rename(url.path, moved.path)
            spin(2) { at(document) == moved.path }
            check("move with unsaved edits: followed, the text is kept and still unsaved",
                  at(document) == moved.path && document.content.string == "Edraft\n" && document.isDocumentEdited)
            check("move with unsaved edits: a save writes the edit at the new place, and nothing at the old one",
                  saveAsMenu(document) && text(moved) == "Edraft\n" && !exists(url))
            type(document, "S")
            check("move with unsaved edits: a second save goes through at the new place too",
                  saveAsMenu(document) && text(moved) == "SEdraft\n" && !exists(url))
            document.close()
        }

        // Moved, and saved at once, before the disk's report was handled.
        if let (url, document) = opened("move/d/quick.md", "quick\n") {
            type(document, "Q")
            let moved = url.deletingLastPathComponent().appendingPathComponent("quick-moved.md")
            rename(url.path, moved.path)
            check("move then an immediate save: written at the new place, nothing at the old one",
                  saveAsMenu(document) && text(moved) == "Qquick\n" && !exists(url) && at(document) == moved.path)
            document.close()
        }

        // Its folder moved: the file got no report of its own. The save finds it.
        if let (url, document) = opened("move/e/inner/deep.md", "deep\n") {
            let from = url.deletingLastPathComponent(), to = folder.appendingPathComponent("move/e/inner-moved")
            rename(from.path, to.path)
            type(document, "F")
            let moved = to.appendingPathComponent("deep.md")
            check("move of its folder: a save writes at the new place, and the old folder is not made again",
                  saveAsMenu(document) && text(moved) == "Fdeep\n" && !exists(from) && at(document) == moved.path)
            document.close()
        }

        // Moved, then a new file appears at the old place: the tab keeps the file it had.
        if let (url, document) = opened("move/f/kept.md", "mine\n") {
            let moved = url.deletingLastPathComponent().appendingPathComponent("kept-moved.md")
            rename(url.path, moved.path)
            try? Data("a new file\n".utf8).write(to: url)
            spin(2) { at(document) == moved.path }
            spin(0.2)
            type(document, "K")
            check("move then a new file at the old place: the tab follows its own file, and leaves the new one alone",
                  at(document) == moved.path && saveAsMenu(document) && text(moved) == "Kmine\n" && text(url) == "a new file\n",
                  "at \(at(document) ?? "nil")")
            document.close()
        }

        // Moved, then rewritten at once at its new place by a new file renamed over it, before the
        // move was handled: still followed, to that new place.
        for unsaved in [false, true] {
            let way = unsaved ? "with unsaved edits" : "with no unsaved edits"
            guard let (url, document) = opened("move/k\(unsaved)/fast.md", "fast\n") else { continue }
            if unsaved { type(document, "U") }
            let moved = url.deletingLastPathComponent().appendingPathComponent("fast-moved.md")
            rename(url.path, moved.path)
            let incoming = url.deletingLastPathComponent().appendingPathComponent(".incoming")
            try? Data("rewritten\n".utf8).write(to: incoming)
            rename(incoming.path, moved.path)
            spin(2) { at(document) == moved.path }
            spin(0.2)
            if unsaved {
                let refused = save(document)
                check("move then an instant rewrite there, \(way): followed, the text kept, and the save "
                      + "does not replace the rewrite nor write at the old place",
                      at(document) == moved.path && document.content.string == "Ufast\n" && refused != nil
                        && text(moved) == "rewritten\n" && !exists(url),
                      "at \(at(document) ?? "nil") text \(document.content.string.debugDescription) refused \(refused != nil) disk \(text(moved).debugDescription)")
            } else {
                check("move then an instant rewrite there, \(way): followed, and the rewrite is shown",
                      at(document) == moved.path && document.content.string == "rewritten\n" && !exists(url),
                      "at \(at(document) ?? "nil") text \(document.content.string.debugDescription)")
            }
            document.close()
        }

        // Its folder moved, then the file was rewritten there by a new file renamed over it.
        if let (url, document) = opened("move/m/inner/note.md", "note\n") {
            let to = folder.appendingPathComponent("move/m/archive")
            rename(url.deletingLastPathComponent().path, to.path)
            let moved = to.appendingPathComponent("note.md"), incoming = to.appendingPathComponent(".incoming")
            try? Data("rewritten\n".utf8).write(to: incoming)
            rename(incoming.path, moved.path)
            spin(2) { at(document) == moved.path && document.content.string == "rewritten\n" }
            check("move of its folder then a rewrite there: followed, and the rewrite is shown",
                  at(document) == moved.path && document.content.string == "rewritten\n" && !exists(url),
                  "at \(at(document) ?? "nil") text \(document.content.string.debugDescription)")
            document.close()
        }

        // Only the case of its name changed.
        if let (url, document) = opened("move/l/case.md", "case\n") {
            let upper = url.deletingLastPathComponent().appendingPathComponent("CASE.md")
            rename(url.path, upper.path)
            spin(2) { document.fileURL?.lastPathComponent == "CASE.md" }
            check("a rename that only changes the case of the name is followed",
                  document.fileURL?.lastPathComponent == "CASE.md", "at \(at(document) ?? "nil")")
            document.close()
        }

        // A new file renamed over it, and a new file swapped into its place: content changes, not moves.
        if let (url, document) = opened("move/g/over.md", "first\n") {
            let incoming = url.deletingLastPathComponent().appendingPathComponent(".incoming")
            try? Data("second\n".utf8).write(to: incoming)
            rename(incoming.path, url.path)
            spin(2) { document.content.string == "second\n" }
            check("rename over it: still a reload at the same place, not a move",
                  document.content.string == "second\n" && at(document) == url.path && !document.isDocumentEdited)
            let swapped = url.deletingLastPathComponent().appendingPathComponent(".swapped")
            try? Data("third\n".utf8).write(to: swapped)
            _ = try? FileManager.default.replaceItemAt(url, withItemAt: swapped)
            spin(2) { document.content.string == "third\n" }
            spin(0.2)
            check("a new file swapped into its place, as Mac apps save: a reload at the same place, not a move",
                  document.content.string == "third\n" && at(document) == url.path, "at \(at(document) ?? "nil")")
            document.close()
        }

        // Deleted, and moved to the Trash: not followed, not written again.
        if let (url, document) = opened("move/h/gone.md", "gone\n") {
            unlink(url.path)
            spin(0.4)
            check("deleted: the tab stays where it was, keeps its text, nothing is written",
                  at(document) == url.path && document.content.string == "gone\n" && !exists(url))
            document.close()
        }
        let trash = folder.appendingPathComponent("move/i/.Trash")
        try? FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        if let (url, document) = opened("move/i/trashed.md", "trashed\n") {
            rename(url.path, trash.appendingPathComponent("trashed.md").path)
            spin(0.4)
            check("moved to the Trash: not followed, it counts as a delete, nothing is written",
                  at(document) == url.path && document.content.string == "trashed\n" && !exists(url))
            document.close()
        }
        // The same, the way Finder moves: through file coordination.
        if let (url, document) = opened("move/i/finder.md", "finder\n") {
            coordinatedMove(url, to: trash.appendingPathComponent("finder.md"))
            spin(0.6)
            check("moved to the Trash the way Finder does: not followed",
                  at(document) == url.path && !exists(url), "at \(at(document) ?? "nil")")
            document.close()
        }
        if let (url, document) = opened("move/j/finder.md", "finder\n") {
            let destination = folder.appendingPathComponent("move/j/finder-moved.md")
            coordinatedMove(url, to: destination)
            spin(2) { at(document) == destination.path }
            check("moved the way Finder does: followed", at(document) == destination.path, "at \(at(document) ?? "nil")")
            document.close()
        }
    }

    // MARK: Plain --wait

    /// What the app tells a `Plain --wait` goes to any process that listens: no path or file name in it.
    private static func waitNotices() {
        let url = write("wait/private-client-plan.md", "x\n")
        var heard: [[AnyHashable: Any]] = []
        let observer = DistributedNotificationCenter.default().addObserver(forName: Wait.opened, object: nil, queue: .main) {
            heard.append($0.userInfo ?? [:])
        }
        defer { DistributedNotificationCenter.default().removeObserver(observer) }
        let document = try? Document(contentsOf: url, ofType: DocumentController.markdownType)
        Wait.noteOpened(url, document: document, error: nil)
        Wait.noteOpened(url, document: nil, error: PlainError.notUTF8(url.lastPathComponent))
        spin(3) { heard.count == 2 }
        let said = heard.map { "\($0)" }.joined(separator: " ")
        let keys = Wait.keys(url)
        check("wait: the notices name the file only by hashes, and the tab by its token",
              heard.count == 2 && !said.contains("private-client-plan") && !said.contains(folder.path)
                && heard[0]["path"] as? String == keys.path && heard[0]["file"] as? String == keys.file && keys.file != nil
                && heard[0]["tab"] as? String == document?.waitToken,
              said)
        check("wait: a refusal carries its reason with the name left out",
              heard.count == 2 && (heard[1]["error"] as? String)?.contains("“{file}” is not UTF-8 text.") == true, said)
        document?.close()
    }

    // MARK: YAML

    /// `.yml` and `.yaml` open as YAML, shown as typed, and a save writes what was typed.
    private static func yaml() {
        let types = (Bundle.main.infoDictionary?["CFBundleDocumentTypes"] as? [[String: Any]]) ?? []
        let declared = types.filter { ($0["LSItemContentTypes"] as? [String]) == [DocumentController.yamlType] }
        check("yaml: the app opens YAML files as an editor, with the same document class as Markdown",
              declared.count == 1 && declared[0]["CFBundleTypeRole"] as? String == "Editor"
                && declared[0]["NSDocumentClass"] as? String == "Plain.Document"
                && (types.first?["LSItemContentTypes"] as? [String]) == [DocumentController.markdownType],
              "\(types)")

        // A name that is not Markdown is shown as typed, as YAML is. What git hands
        // an editor has no extension; what Claude Code and Codex hand it ends in `.md`.
        let names = ["a.yml", "b.yaml", "C.YML", "d.Yaml", "e.md", "f.markdown", "g.txt", "h", "i.yml.md", "j.md.yml",
                     "E.MD", "COMMIT_EDITMSG", "git-rebase-todo", "claude-prompt-0123abcd.md", ".tmp5KWKT5.md"]
        let yaml = DocumentController.yamlType, markdown = DocumentController.markdownType
        let found = names.map { DocumentController.type(of: URL(fileURLWithPath: "/x/\($0)")) }
        check("yaml: .md and .markdown are Markdown in any case, any other name is shown as typed",
              found == [yaml, yaml, yaml, yaml, markdown, markdown, yaml, yaml, markdown, yaml,
                        markdown, yaml, yaml, markdown, markdown], "\(found)")

        let source = "# not a heading\nkey: **value**\n- [ ] item\n| a | b |\n|---|---|\n```\nlast: [l](u)"
        let url = write("yaml/config.yml", source)
        guard let document = try? Document(contentsOf: url, ofType: yaml) else {
            check("yaml: opens", false)
            return
        }
        let styled = document.content.styledTables()
        let indent = UInt64(0x3F) << Style.indentShift
        check("yaml: a YAML document is styled as typed: every character mono, no table, no code block",
              document.content.isYAML && styled?.tables.isEmpty == true && document.content.codeBlocks.isEmpty
                && styled?.styles.allSatisfy({ $0 & ~indent == Style.mono.rawValue }) == true,
              "yaml \(document.content.isYAML) tables \(String(describing: styled?.tables.count))")
        check("yaml: Save As keeps it YAML, and Markdown stays Markdown",
              document.writableTypes(for: .saveAsOperation) == [yaml]
                && (try? Document(contentsOf: write("yaml/notes.md", "x\n"), ofType: markdown))?
                    .writableTypes(for: .saveAsOperation) == [markdown])
        let unchanged = save(document) == nil && text(url) == source
        edit(document, insert: "  ", at: 0)
        let edited = save(document) == nil && text(url) == "  " + source
        check("yaml: open then save changes no byte, an edit then save changes only those bytes",
              unchanged && edited, "unchanged \(unchanged) edited \(edited)")
        check("yaml: still YAML after a save", document.content.isYAML && document.fileType == yaml)

        // What an editor is handed keeps its name: ⌘S on git's COMMIT_EDITMSG wrote COMMIT_EDITMSG.yml.
        for name in ["typed/COMMIT_EDITMSG", "typed/notes.txt", "typed/a.yaml", "typed/b.md"] {
            let file = write(name, "# a comment\n")
            guard let typed = try? Document(contentsOf: file, ofType: DocumentController.type(of: file)) else {
                check("typed: \(name) opens", false)
                continue
            }
            edit(typed, insert: "x", at: 0)
            let saved = saveAsMenu(typed)
            let folder = listing(file)
            check("typed: ⌘S on \(name) writes that file, under its own name",
                  saved && typed.fileURL?.lastPathComponent == file.lastPathComponent && text(file) == "x# a comment\n"
                    && folder == [file.lastPathComponent], "at \(typed.fileURL?.path ?? "nil"), folder \(folder)")
            typed.close()
            try? FileManager.default.removeItem(at: file)
        }
    }
}
