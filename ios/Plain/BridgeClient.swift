import Foundation
import CryptoKit

struct RemoteRecent: Codable, Sendable { let path:String;let name:String;let place:String;let modified:Double;let bytes:Int }
struct RemoteVersion: Codable, Sendable { let hash:String;let modified:Double }
/// What the Mac's Plain answered to Send to Agent: `outcome` "sent" or "held", and the words to show.
struct SendAnswer: Codable, Sendable { let outcome:String;let words:String;var detail:String?=nil;var uncertain:Bool?=nil }
struct RemoteFile: Sendable { let bytes:Data;let hash:String;let modified:Double;var path:String?=nil }
enum BridgeFailure: Error, LocalizedError {
    case conflict(RemoteFile),message(String)
    var errorDescription:String? {
        switch self { case .conflict:return "The Mac file changed. Your edits have been merged for review."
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
    func request(_ mac:PairedMac,endpoint:String,path:String?=nil,body:Data?=nil,hash:String?=nil,sendID:String?=nil) async throws -> (Data,HTTPURLResponse) {
        guard var url=URLComponents(string:mac.address),url.user == nil,url.password == nil,url.query == nil,url.fragment == nil else { throw BridgeFailure.message("Use the Mac's HTTPS tailnet address.") }
        var fixture=false
        #if DEBUG || PLAIN_TESTING
        fixture=ProcessInfo.processInfo.environment["PLAIN_LOOPBACK_TEST_LOGIN"] != nil && url.host == "127.0.0.1" && url.port == 7494
        #endif
        guard url.scheme == "https" || (fixture && url.scheme == "http") else { throw BridgeFailure.message("Use HTTPS for this Mac.") }
        url.path=endpoint;url.queryItems=path.map { [URLQueryItem(name:"path",value:$0)] }
        guard let address=url.url else { throw BridgeFailure.message("Invalid Mac address.") }
        var request=URLRequest(url:address);request.timeoutInterval=endpoint == "/v1/recents" ? 30 : sendID != nil ? 75 : 10
        request.setValue("Bearer "+mac.token,forHTTPHeaderField:"Authorization")
        #if DEBUG || PLAIN_TESTING
        if fixture { request.setValue(ProcessInfo.processInfo.environment["PLAIN_LOOPBACK_TEST_LOGIN"],forHTTPHeaderField:"Tailscale-User-Login") }
        #endif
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
    func recents(_ mac:PairedMac) async throws -> [RemoteRecent] { try JSONDecoder().decode([RemoteRecent].self,from:await request(mac,endpoint:"/v1/recents").0) }
    func read(_ mac:PairedMac,path:String) async throws -> RemoteFile { let (data,response)=try await request(mac,endpoint:"/v1/file",path:path);return try remote(data,response) }
    func version(_ mac:PairedMac,path:String) async throws -> RemoteVersion { try JSONDecoder().decode(RemoteVersion.self,from:await request(mac,endpoint:"/v1/version",path:path).0) }
    func send(_ mac:PairedMac,path:String,hash:String,id:String) async throws -> SendAnswer { try JSONDecoder().decode(SendAnswer.self,from:await request(mac,endpoint:"/v1/send",path:path,hash:hash,sendID:id).0) }
    func write(_ mac:PairedMac,path:String,bytes:Data,hash:String) async throws -> RemoteVersion { try JSONDecoder().decode(RemoteVersion.self,from:await request(mac,endpoint:"/v1/file",path:path,body:bytes,hash:hash).0) }
}
