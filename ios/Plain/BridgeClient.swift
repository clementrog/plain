import Foundation
import CryptoKit

struct RemoteRecent: Codable, Sendable { let path:String;let name:String;let place:String;let modified:Double;let bytes:Int }
struct RemoteVersion: Codable, Sendable { let hash:String;let modified:Double }
/// What the Mac's Plain answered to Send to Agent: `outcome` "sent" or "held", and the words to show.
struct SendAnswer: Codable, Sendable { let outcome:String;let words:String;var detail:String?=nil;var uncertain:Bool?=nil }
struct RemoteFile: Sendable { let bytes:Data;let hash:String;let modified:Double;var path:String?=nil }
enum BridgeFailure: Error, LocalizedError {
    /// `away`: the Mac's address answered for it (Tailscale Serve, 502 to 504) but Plain's bridge behind it did not.
    case conflict(RemoteFile),message(String),away
    var errorDescription:String? {
        switch self { case .conflict:return "The Mac file changed. Your edits have been merged for review."
        case .away:return "The Mac did not answer."
        case .message(let text):return text }
    }
}
private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping @Sendable (URLRequest?)->Void) { completionHandler(nil) }
}
struct BridgeClient: Sendable {
    private let session:URLSession?
    private static let live=URLSession(configuration:.ephemeral,delegate:NoRedirects(),delegateQueue:nil)
    init(session:URLSession?=nil) { self.session=session }
    static func hash(_ bytes:Data) -> String { SHA256.hash(data:bytes).map { String(format:"%02x",$0) }.joined() }
    /// What every request to a Mac starts from: its checked address, its token, and in tests the fixture's login.
    private func prepared(_ mac:PairedMac,endpoint:String,items:[URLQueryItem]?) throws -> URLRequest {
        guard var url=URLComponents(string:mac.address),url.user == nil,url.password == nil,url.query == nil,url.fragment == nil else { throw BridgeFailure.message("Use the Mac's HTTPS tailnet address.") }
        var fixture=false
        #if DEBUG || PLAIN_TESTING
        fixture=ProcessInfo.processInfo.environment["PLAIN_LOOPBACK_TEST_LOGIN"] != nil && url.host == "127.0.0.1"
        #endif
        guard url.scheme == "https" || (fixture && url.scheme == "http") else { throw BridgeFailure.message("Use HTTPS for this Mac.") }
        url.path=endpoint;url.queryItems=items
        guard let address=url.url else { throw BridgeFailure.message("Invalid Mac address.") }
        var request=URLRequest(url:address)
        request.setValue("Bearer "+mac.token,forHTTPHeaderField:"Authorization")
        #if DEBUG || PLAIN_TESTING
        if fixture { request.setValue(ProcessInfo.processInfo.environment["PLAIN_LOOPBACK_TEST_LOGIN"],forHTTPHeaderField:"Tailscale-User-Login") }
        #endif
        return request
    }
    func request(_ mac:PairedMac,endpoint:String,path:String?=nil,body:Data?=nil,hash:String?=nil,sendID:String?=nil) async throws -> (Data,HTTPURLResponse) {
        var request=try prepared(mac,endpoint:endpoint,items:path.map { [URLQueryItem(name:"path",value:$0)] })
        request.timeoutInterval=endpoint == "/v1/recents" ? 30 : sendID != nil ? 75 : 10
        if let body { request.httpMethod="PUT";request.httpBody=body;request.setValue("text/plain; charset=utf-8",forHTTPHeaderField:"Content-Type") }
        if let hash { request.setValue("\"\(hash)\"",forHTTPHeaderField:"If-Match") }
        // The Mac's Plain answers within 60 s; one id per tap, kept for a retry, so a send never runs twice.
        if let sendID { request.httpMethod="POST";request.setValue(sendID,forHTTPHeaderField:"X-Plain-Send") }
        #if targetEnvironment(simulator) && (DEBUG || PLAIN_TESTING)
        let tracing=ProcessInfo.processInfo.environment["PLAIN_PROCESS_TIMING"] == "1"
        if tracing { FrameMetrics.event("request_sent "+endpoint) }
        #endif
        let (data,response)=try await (session ?? Self.live).data(for:request)
        #if targetEnvironment(simulator) && (DEBUG || PLAIN_TESTING)
        if tracing {
            let received=Date().timeIntervalSince1970
            FrameMetrics.event("response "+endpoint,at:received)
            if let http=response as? HTTPURLResponse {
                for (header,phase) in [("X-Plain-Received","bridge_received"),("X-Plain-Work-Started","bridge_work_started"),("X-Plain-Response","bridge_response")] {
                    if let value=http.value(forHTTPHeaderField:header),let at=Double(value) { FrameMetrics.event(phase+" "+endpoint,at:at) }
                }
            }
        }
        #endif
        guard let response=response as? HTTPURLResponse else { throw BridgeFailure.message("The Mac did not answer.") }
        guard data.count <= 5_000_000 else { throw BridgeFailure.message("File exceeds 5 MB.") }
        if Self.gateway.contains(response.statusCode) { throw BridgeFailure.away }
        if response.statusCode == 409 { throw BridgeFailure.conflict(try remote(data,response)) }
        guard response.statusCode == 200 else { throw BridgeFailure.message(String(data:data,encoding:.utf8) ?? "Mac request failed (\(response.statusCode)).") }
        return (data,response)
    }
    private func remote(_ data:Data,_ response:HTTPURLResponse) throws -> RemoteFile {
        _=try RawText(data)
        let hash=Self.hash(data)
        guard response.value(forHTTPHeaderField:"ETag") == "\"\(hash)\"" else { throw BridgeFailure.message("The Mac returned an invalid file version.") }
        return RemoteFile(bytes:data,hash:hash,modified:Double(response.value(forHTTPHeaderField:"X-Plain-Modified") ?? "") ?? 0,path:response.value(forHTTPHeaderField:"X-Plain-Path")?.removingPercentEncoding)
    }
    /// Whether a Mac opens its files to this iPhone now, asked of the Mac. Only its own "Wrong token." means
    /// that the code stopped counting: anything else that is not a yes is a Mac that can't be reached.
    func state(_ mac:PairedMac) async -> MacState {
        struct Folders:Decodable { let folders:[String] }
        func ask(_ endpoint:String) async throws -> (Int,Data) {
            var request=try prepared(mac,endpoint:endpoint,items:nil)
            request.timeoutInterval=10
            let (data,response)=try await (session ?? Self.live).data(for:request)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0,data)
        }
        do {
            var (status,data)=try await ask("/v1/folders")
            if status == 200 { return .connected(folders:try JSONDecoder().decode(Folders.self,from:data).folders) }
            // An older Plain on the Mac turns this route away before it looks at the token. It does look
            // at it for a version asked of no file, and only then says that the request is malformed.
            if status == 404 {
                (status,data)=try await ask("/v1/version")
                if status == 400 { return .connected(folders:nil) }
            }
            return status == 401 && data == Data("Wrong token.".utf8) ? .needsNewCode : .unreachable
        } catch { return .unreachable }
    }
    func recents(_ mac:PairedMac) async throws -> [RemoteRecent] { try JSONDecoder().decode([RemoteRecent].self,from:await request(mac,endpoint:"/v1/recents").0) }
    func read(_ mac:PairedMac,path:String) async throws -> RemoteFile { let (data,response)=try await request(mac,endpoint:"/v1/file",path:path);return try remote(data,response) }
    func version(_ mac:PairedMac,path:String) async throws -> RemoteVersion { try JSONDecoder().decode(RemoteVersion.self,from:await request(mac,endpoint:"/v1/version",path:path).0) }
    func send(_ mac:PairedMac,path:String,hash:String,id:String) async throws -> SendAnswer { try JSONDecoder().decode(SendAnswer.self,from:await request(mac,endpoint:"/v1/send",path:path,hash:hash,sendID:id).0) }
    func write(_ mac:PairedMac,path:String,bytes:Data,hash:String) async throws -> RemoteVersion { try JSONDecoder().decode(RemoteVersion.self,from:await request(mac,endpoint:"/v1/file",path:path,body:bytes,hash:hash).0) }

    /// What the tailnet's proxy answers when the bridge behind it is stopped.
    static let gateway:Set<Int>=[502,503,504]
    /// The most bytes one answer about a file beside a note may hold: the bridge's own limit.
    static let assetPiece=4*1024*1024
    /// True for a request that never reached the Mac: it is asleep, off the tailnet, or the phone is offline.
    static func unreachable(_ error:Error) -> Bool {
        if case BridgeFailure.away=error { return true }
        guard let error=error as? URLError else { return false }
        return [.cannotConnectToHost,.cannotFindHost,.dnsLookupFailed,.notConnectedToInternet,.networkConnectionLost,.timedOut].contains(error.code)
    }
    /// One piece of a picture, drawing or movie beside a note on the Mac, read only: the bridge's
    /// `/v1/asset`. `path` is written from the note's folder. A piece is checked against what was
    /// asked before it is trusted: where it starts, how long it is, which version of the file it is.
    func asset(_ mac:PairedMac,doc:String,path:String,from:Int,through:Int?=nil,ifMatch:String?=nil,ifNoneMatch:String?=nil) async throws -> AssetAnswer {
        var request=try prepared(mac,endpoint:"/v1/asset",items:[URLQueryItem(name:"doc",value:doc),URLQueryItem(name:"path",value:path)])
        request.timeoutInterval=30
        request.setValue("bytes=\(from)-\(through.map(String.init) ?? "")",forHTTPHeaderField:"Range")
        if let ifMatch { request.setValue(ifMatch,forHTTPHeaderField:"If-Match") }
        if let ifNoneMatch { request.setValue(ifNoneMatch,forHTTPHeaderField:"If-None-Match") }
        let (data,answer)=try await (session ?? Self.live).data(for:request)
        guard let response=answer as? HTTPURLResponse else { throw BridgeFailure.message("The Mac did not answer.") }
        if Self.gateway.contains(response.statusCode) { throw BridgeFailure.away }
        let mark=response.value(forHTTPHeaderField:"X-Plain-Asset"),words=String(data:data.prefix(200),encoding:.utf8) ?? ""
        let invalid=BridgeFailure.message("The Mac returned an invalid piece of a file.")
        switch response.statusCode {
        case 206:
            // Content-Range: bytes first-last/total
            guard let etag=response.value(forHTTPHeaderField:"ETag"),let range=response.value(forHTTPHeaderField:"Content-Range"),range.hasPrefix("bytes ") else { throw invalid }
            let parts=range.dropFirst(6).split(whereSeparator:{ $0 == "-" || $0 == "/" }).map { Int($0) }
            guard parts.count == 3,let first=parts[0],let last=parts[1],let total=parts[2],first == from,last >= first,last < total,
                  through.map({ last <= $0 }) ?? true,data.count == last-first+1,data.count <= Self.assetPiece,ifMatch.map({ $0 == etag }) ?? true else { throw invalid }
            return .piece(data,total:total,etag:etag)
        case 304: return .same
        // An empty file has no range to give.
        case 416:
            guard response.value(forHTTPHeaderField:"Content-Range") == "bytes */0",let etag=response.value(forHTTPHeaderField:"ETag") else { throw invalid }
            return .piece(Data(),total:0,etag:etag)
        case 412: return .changed
        case 404: return mark == "missing" ? .missing : mark == "note" ? .note("This note is no longer available on this Mac.") : .old
        case 401: return .notPaired
        case 403: return mark == "refused" ? .refused : mark == "note" ? .note("This note is no longer available on this Mac.") : .notPaired
        case 413:
            if mark != "note",let size=response.value(forHTTPHeaderField:"X-Plain-Asset-Size").flatMap({ Int($0) }) { return .tooLarge(size) }
            return .note("This note can't be read from this Mac: "+words)
        default:
            if mark == "note" { return .note("This note can't be read from this Mac: "+words) }
            throw BridgeFailure.message(words.isEmpty ? "Mac request failed (\(response.statusCode))." : words)
        }
    }
}
/// What a Mac answered about one file beside a note.
enum AssetAnswer: Sendable, Equatable {
    case piece(Data,total:Int,etag:String)
    /// The file is the version the phone has.
    case same
    case missing
    /// Outside the note's folder, through a link, hidden, or a kind of file the phone does not show.
    case refused
    /// Not the version asked for any more.
    case changed
    case tooLarge(Int)
    /// The note itself is no longer served: renamed, deleted, or no longer text. With the words to show.
    case note(String)
    /// The Mac no longer knows this phone.
    case notPaired
    /// A Mac whose Plain is older than this route.
    case old
}
