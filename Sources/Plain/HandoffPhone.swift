import Foundation
import PlainKit

/// Send to Agent from the iPhone. The phone saves through the bridge (`plain-bridge`), then asks it to send;
/// the bridge checks the file on disk is the version the phone saved and runs `Plain --send <file>`, with
/// those bytes on stdin. This runs no app, whether Plain is open or not, and does what ⇧⌘D does
/// (`Document.handOff`): the same baseline as a tab opened on that text, the same session, the same line.
/// The phone has no sheet: when no session can take the line, the reason goes back instead.
enum PhoneSend {
    /// Whether Plain runs as the app, in another process. The checks answer it themselves.
    nonisolated(unsafe) static var plainRunning: () -> Bool = Changes.isPlainRunning

    /// `Plain --send <file>`, the saved text on stdin. Prints one JSON line: `outcome` ("sent" or "held"),
    /// `words` for the phone, `detail` ("2 notes"), and `uncertain` when the line may have reached a
    /// session although the answer says otherwise: the phone then retries with the same id, never anew.
    static func run(_ arguments: [String]) -> Int32 {
        guard arguments.count == 1, arguments[0].hasPrefix("/") else {
            print("usage: Plain --send <file>  (the saved text on stdin)")
            return 2
        }
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard let text = FileCodec.decode(data)?.text else {
            print(encode(["outcome": "held", "words": "This file is not UTF-8 text. Nothing sent."]))
            return 0
        }
        print(send(path: arguments[0], text: text, date: Date()))
        return 0
    }

    static func send(path given: String, text: String, date: Date) -> String {
        let path = SeenStore.path(of: URL(fileURLWithPath: given))
        // ⇧⌘D refuses while a tab has conflicts; a tab holding edits not on disk covers them, as `--changes` tells.
        if SeenStore.read(path)?.unsaved == true && plainRunning() {
            return answer(.held("Plain on the Mac has unsaved edits to this file. Save or close them there, then send again. Nothing sent."))
        }
        let yaml = ["yml", "yaml"].contains((path as NSString).pathExtension.lowercased())
        let prepared = Document.prepare(path: path, text: text, yaml: yaml, date: date, opened: true)
        switch prepared {
        case .stop(let why): return answer(.held(why))
        case .remote: return answer(.held("Plain could not send this file."))
        case .ready(let line, let writer, let sent, let base):
            // As `Document.handOff`: a session of the other Mac that made this text first, else the writer here.
            let outcome: Delivery.Outcome
            if let away = Remote.deliverAway(line: line, path: path, base: base, chosen: writer) {
                if case .needsSession(let why) = away.outcome { outcome = .needsSession("On the \(away.origin.mac): \(why)") }
                else { outcome = away.outcome }
            } else {
                let writer = writer?.mac == nil ? writer : nil
                outcome = writer.map { Delivery.deliver(line, to: $0) }
                    ?? .needsSession("Plain does not know which session wrote this file.")
            }
            return answer(outcome, detail: sent)
        }
    }

    /// The entry as opening `text` in a tab would leave it (`rememberOnOpen`): the last version someone else
    /// wrote stays only while the file is still Plain's own last save; else this text is someone else's.
    static func asOpened(_ entry: SeenEntry?, path: String, text: String) -> SeenEntry? {
        guard SeenStore.fits(text) else { return entry }
        var entry = entry ?? SeenEntry(path: path, seen: text)
        let stamp = FileStamp.of(URL(fileURLWithPath: path))
        if !SeenStore.same(entry.saved, text) || stamp == nil || entry.savedStamp != stamp { entry.other = text }
        return entry
    }

    /// Held answers after which the line may still have reached the session: pressing again could send it twice.
    static func isUncertain(_ words: String) -> Bool {
        words.contains("may have got it") || words.hasPrefix("The line is typed")
    }

    private static func answer(_ outcome: Delivery.Outcome, detail: String = "") -> String {
        var object: [String: Any] = ["detail": detail]
        switch outcome {
        case .sent(let words): object["outcome"] = "sent"; object["words"] = words
        case .held(let words):
            object["outcome"] = "held"; object["words"] = words
            if isUncertain(words) { object["uncertain"] = true }
        case .needsSession(let why):
            object["outcome"] = "held"; object["words"] = why + " Nothing sent. The handoff file is kept."
        }
        return encode(object)
    }

    private static func encode(_ object: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]))
            .map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}
