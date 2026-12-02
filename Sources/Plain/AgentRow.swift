import AppKit
import PlainKit

/// The ⌘K palette's Agent row: Send to Agent, as ⇧⌘D runs it, named after the agent the edits
/// would go to. Asked each time the palette opens, so it must stay quick: it reads only this
/// file's lines of the record of writers.
extension Document {
    var agentCommand: AgentCommand? {
        guard canSendToAgent else { return nil }
        // An untitled tab goes to the sheet: no agent wrote it.
        let writer = fileURL.flatMap { Self.lastWriter(of: seenPath ?? SeenStore.path(of: $0)) }
        return AgentCommand(writer: writer.map { $0.agent == "codex" ? .codex : .claude },
                            keys: Commands.keys("d", [.command, .shift])) { [weak self] in self?.sendToAgent(nil) }
    }

    /// The session Send to Agent would pick for this file, as `Writers.choose` picks it. Only the
    /// lines that hold the path are decoded; what Plain remembers of the file is read only when
    /// the file belongs to two agents.
    static func lastWriter(of path: String) -> WriterRecord? {
        let records = Writers.candidates(writes: lines(of: path, in: Writers.file), links: lines(of: path, in: Links.file))
        guard Set(records.map(\.agent)).count > 1 else { return records.last }
        return Writers.choose(records, other: SeenStore.read(path)?.other)
    }

    private static func lines(of path: String, in file: URL) -> [WriterRecord] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        let decoder = JSONDecoder()
        let needle = Data(path.utf8), newline = UInt8(ascii: "\n")
        var records: [WriterRecord] = []
        var from = data.startIndex
        while from < data.endIndex, let found = data.range(of: needle, in: from..<data.endIndex) {
            let start = data[..<found.lowerBound].lastIndex(of: newline).map { $0 + 1 } ?? data.startIndex
            let end = data[found.upperBound...].firstIndex(of: newline) ?? data.endIndex
            if let record = try? decoder.decode(WriterRecord.self, from: data[start..<end]), record.path == path { records.append(record) }
            from = end
        }
        return records
    }
}
