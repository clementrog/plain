import Foundation
import Network

struct RequestHead {
    static let maxBytes = 8 * 1024
    static let separator = Data([13, 10, 13, 10])
    static let malformed = DoorError(status: 400, message: "Malformed HTTP request.")
    let method, path: String
    let headers: [String: String]
    let length: Int

    init(_ data: Data) throws {
        guard data.count <= Self.maxBytes, let text = String(data: data, encoding: .utf8) else { throw Self.malformed }
        let lines = text.components(separatedBy: "\r\n")
        let start = lines[0].split(separator: " ", omittingEmptySubsequences: false)
        guard start.count == 3, start[2] == "HTTP/1.1" else { throw Self.malformed }
        method = String(start[0])
        path = String(start[1])
        var fields: [String: String] = [:]
        for line in lines.dropFirst() {
            let pair = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2, pair[0].range(of: #"^[A-Za-z0-9!#$%&'*+.^_`|~-]+$"#, options: .regularExpression) != nil,
                  !pair[1].unicodeScalars.contains(where: { $0.value < 32 && $0.value != 9 || $0.value == 127 }) else {
                throw Self.malformed
            }
            let name = pair[0].lowercased()
            guard fields[name] == nil else { throw Self.malformed }
            fields[name] = pair[1].trimmingCharacters(in: .whitespaces)
        }
        guard fields["transfer-encoding"] == nil else { throw Self.malformed }
        if let value = fields["content-length"] {
            guard !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }) else { throw Self.malformed }
            length = Int(value) ?? .max
        } else {
            length = 0
        }
        headers = fields
    }
}

// One request per connection. The socket and all framing state stay on the listener's queue.
final class HTTPConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let door: PhoneDoor
    private let bridge: BridgeFiles
    private var bytes = Data()
    private var head: RequestHead?
    private var reading = true

    init(_ connection: NWConnection, queue: DispatchQueue, door: PhoneDoor, bridge: BridgeFiles) {
        self.connection = connection
        self.queue = queue
        self.door = door
        self.bridge = bridge
    }

    func start() {
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 10) { [weak self] in
            if let self, self.reading { self.connection.cancel() }
        }
        receive()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, complete, error in
            if error != nil { self.connection.cancel(); return }
            if let data { self.bytes.append(data) }
            do {
                if try self.frame() { return }
                if complete { throw RequestHead.malformed }
                self.receive()
            } catch let error as DoorError {
                self.respond(Self.error(error.status,error.message))
            } catch {
                self.respond(Self.error(400,"Malformed request."))
            }
        }
    }

    private func frame() throws -> Bool {
        if head == nil {
            guard let separator = bytes.range(of: RequestHead.separator) else {
                if bytes.count >= RequestHead.maxBytes + RequestHead.separator.count { throw RequestHead.malformed }
                return false
            }
            let parsed = try RequestHead(Data(bytes[..<separator.lowerBound]))
            try door.authorize(method: parsed.method, path: parsed.path, headers: parsed.headers, bodySize: parsed.length)
            head = parsed
            bytes = Data(bytes[separator.upperBound...])
        }
        guard let head else { return false }
        if bytes.count > head.length { throw RequestHead.malformed }
        guard bytes.count == head.length else { return false }
        let body=bytes
        reading = false
        let received=Date().timeIntervalSince1970
        let endpoint=URLComponents(string:head.path)?.path
        let asset=endpoint == "/v1/asset"
        let workQueue=["/v1/recents","/v1/folders"].contains(endpoint) ? DispatchQueue.global(qos:.userInitiated) : endpoint == "/v1/send" ? bridge.send.queue : asset ? bridge.assetQueue : bridge.queue
        workQueue.async {
            // One asset answer in memory at a time: its slot is held from before the read until the
            // answer is sent, or its connection is gone.
            let release=asset ? self.bridge.holdAssetSlot() : nil
            let started=Date().timeIntervalSince1970
            var response:BridgeResponse
            do { response=try self.bridge.handle(head,body:body) }
            catch let error as DoorError { response=Self.error(error.status,error.message) }
            catch let error as PlainError { response=Self.error(500,error.localizedDescription + " " + (error.recoverySuggestion ?? "")) }
            catch { response=Self.error(500,"Plain couldn’t read or save this file.") }
            if ProcessInfo.processInfo.environment["PLAIN_TRACE_OPEN"] == "1" {
                response.headers["X-Plain-Received"]=String(received)
                response.headers["X-Plain-Work-Started"]=String(started)
                response.headers["X-Plain-Response"]=String(Date().timeIntervalSince1970)
            }
            let completed=response
            self.queue.async {
                self.respond(completed,then:release)
                // A phone that stopped reading does not keep the slot, nor the answer in memory.
                if let release { self.queue.asyncAfter(deadline:.now()+BridgeFiles.assetSendLimit) { self.connection.cancel();release() } }
            }
        }
        return true
    }

    private static func error(_ status:Int,_ message:String) -> BridgeResponse {
        BridgeResponse(status:status,bytes:Data(message.utf8),headers:["Content-Type":"text/plain; charset=utf-8"])
    }
    private func respond(_ response:BridgeResponse,then done:(()->Void)?=nil) {
        reading=false
        let reason:String
        switch response.status {
        case 200: reason="OK"
        case 206: reason="Partial Content"
        case 304: reason="Not Modified"
        case 400: reason="Bad Request"
        case 401: reason="Unauthorized"
        case 403: reason="Forbidden"
        case 404: reason="Not Found"
        case 405: reason="Method Not Allowed"
        case 409: reason="Conflict"
        case 412: reason="Precondition Failed"
        case 413: reason="Content Too Large"
        case 415: reason="Unsupported Media Type"
        case 416: reason="Range Not Satisfiable"
        case 428: reason="Precondition Required"
        default: reason="Internal Server Error"
        }
        // A 304 has no body, and says nothing of the length of the file it stands for.
        var header="HTTP/1.1 \(response.status) \(reason)\r\n"+(response.status == 304 ? "" : "Content-Length: \(response.bytes.count)\r\n")+"Cache-Control: no-store\r\nConnection: close\r\n"
        for (name,value) in response.headers { header += "\(name): \(value)\r\n" }
        header += "\r\n"
        connection.send(content:Data(header.utf8)+response.bytes,contentContext:.finalMessage,isComplete:true,
                        completion:.contentProcessed { [connection] _ in connection.cancel();done?() })
    }
}
