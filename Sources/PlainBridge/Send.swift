import Foundation
import Darwin

/// What `Plain --send` answered, passed on to the phone as it is.
struct SendAnswer: Codable, Equatable {
    var outcome: String
    var words: String
    var detail: String?
    /// The line may have reached a session although the answer says otherwise: the phone retries with
    /// the same id, which gets this same answer back, never a second send.
    var uncertain: Bool?
}

/// `POST /v1/send?path=…`: Send to Agent from the phone. The Mac's Plain does the work (`Plain --send`,
/// HandoffPhone.swift), on the bytes the bridge read and checked are the version the phone saved.
/// Sends run one at a time, on their own queue: a slow Rex or ssh call never holds up reads and saves.
/// Each tap has an id; the last answers are kept by id, so a retried or doubled request runs once.
final class BridgeSend: @unchecked Sendable {
    let queue = DispatchQueue(label: "plain.bridge.send")
    let plain: String
    let timeout: TimeInterval
    /// Only touched on `queue`.
    private var answers: [(id: String, answer: SendAnswer)] = []
    private var runs = 0

    init(plain: String = ProcessInfo.processInfo.environment["PLAIN_BRIDGE_PLAIN"] ?? "/Applications/Plain.app/Contents/MacOS/Plain",
         timeout: TimeInterval = 60) {
        self.plain = plain
        self.timeout = timeout
        // An old or failing Plain may exit before it reads the text: the write must not end the bridge.
        signal(SIGPIPE, SIG_IGN)
    }

    /// How many times Plain was started: for the tests.
    var started: Int { queue.sync { runs } }

    /// On `queue`.
    func handle(_ head: RequestHead, files: BridgeFiles) throws -> BridgeResponse {
        guard let id = head.headers["x-plain-send"], id.range(of: #"^[A-Za-z0-9-]{8,64}$"#, options: .regularExpression) != nil else {
            throw DoorError(status: 400, message: "Send id required.")
        }
        if let kept = answers.first(where: { $0.id == id }) { return try .json(kept.answer) }
        let paths = URLComponents(string: head.path)?.queryItems?.filter { $0.name == "path" } ?? []
        guard paths.count == 1, let path = paths[0].value else { throw RequestHead.malformed }
        guard let expected = head.headers["if-match"] else { throw DoorError(status: 428, message: "If-Match required.") }
        let url = try files.resolve(path)
        let bytes = try files.queue.sync { try files.read(url) }
        let answer: SendAnswer
        if expected != "\"\(BridgeFiles.hash(bytes))\"" && expected != BridgeFiles.hash(bytes) {
            answer = SendAnswer(outcome: "held", words: "The file changed on the Mac since your save. Nothing sent.")
        } else {
            answer = run(url.path, bytes)
        }
        answers.append((id, answer))
        if answers.count > 50 { answers.removeFirst(answers.count - 50) }
        return try .json(answer)
    }

    private func held(_ words: String, uncertain: Bool? = nil) -> SendAnswer {
        SendAnswer(outcome: "held", words: words, uncertain: uncertain)
    }

    /// Plain, the bytes on stdin, its one JSON line back. Nothing of the text or the answer is logged.
    private func run(_ path: String, _ bytes: Data) -> SendAnswer {
        guard FileManager.default.isExecutableFile(atPath: plain) else { return held("Plain isn't installed on this Mac. Nothing sent.") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: plain)
        process.arguments = ["--send", path]
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch { return held("Plain on this Mac did not start. Nothing sent.") }
        runs += 1
        let writer = input.fileHandleForWriting
        DispatchQueue.global(qos: .userInitiated).async {
            try? writer.write(contentsOf: bytes)
            try? writer.close()
        }
        var data = Data()
        let reading = DispatchGroup()
        reading.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            data = output.fileHandleForReading.readDataToEndOfFile()
            reading.leave()
        }
        guard done.wait(timeout: .now() + timeout) == .success else {
            process.terminate()
            return held("The Mac's Plain did not answer in time: the session may have got it. Look there before you send again.",
                        uncertain: true)
        }
        reading.wait()
        if process.terminationStatus == 2, String(decoding: data, as: UTF8.self).contains("unknown command") {
            return held("This Mac's Plain is older than its bridge: install the new Plain there. Nothing sent.")
        }
        guard process.terminationStatus == 0, let answer = try? JSONDecoder().decode(SendAnswer.self, from: data),
              ["sent", "held"].contains(answer.outcome) else {
            return held("Plain on this Mac gave no answer the bridge can read: the session may have got it. Look there before you send again.",
                        uncertain: true)
        }
        return answer
    }
}
