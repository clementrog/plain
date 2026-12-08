import XCTest
import Foundation
import Network
import Darwin
@testable import PlainBridge

final class PlainBridgeTests: XCTestCase {
    var folder:URL!
    var files:BridgeFiles!
    override func setUpWithError() throws {
        folder=FileManager.default.temporaryDirectory.appending(path:"plain-bridge-tests-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        folder=URL(fileURLWithPath:BridgeFiles.real(folder.path)!)
        files=BridgeFiles(roots:[folder])
    }
    override func tearDownWithError() throws {
        FileCodec.beforeSwap=nil;FileCodec.afterSwap=nil;FileCodec.beforeCleanup=nil;FileCodec.whileRemoving=nil
        try? FileManager.default.removeItem(at:folder)
    }
    func file(_ name:String="note.md",_ data:Data=Data("base\n".utf8)) throws -> URL {
        let url=folder.appending(path:name)
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        try data.write(to:url);return url
    }
    func head(_ method:String="GET",path:String="/v1/recents",headers:String="") throws -> RequestHead {
        try RequestHead(Data("\(method) \(path) HTTP/1.1\r\nHost: 127.0.0.1:7494\r\nTailscale-User-Login: owner@example.test\r\nAuthorization: Bearer test-token\(headers)".utf8))
    }
    func route(_ url:URL) -> String {
        var c=URLComponents();c.path="/v1/file";c.queryItems=[URLQueryItem(name:"path",value:url.path)];return c.string!
    }
    func request(_ h:RequestHead,_ body:Data=Data()) throws -> BridgeResponse { try files.queue.sync { try files.handle(h,body:body) } }
    /// A stand-in for the Mac's Plain: keeps what it got on stdin and its arguments, counts its runs, answers `reply`.
    func fakePlain(_ reply:String,status:Int32=0) throws -> URL {
        let script=folder.appending(path:"fake-plain")
        let text="#!/bin/sh\ncat > \"\(folder.path)/stdin\"\necho \"$@\" > \"\(folder.path)/args\"\necho run >> \"\(folder.path)/runs\"\nprintf '%s\\n' '\(reply)'\nexit \(status)\n"
        try Data(text.utf8).write(to:script)
        chmod(script.path,0o755)
        return script
    }
    func send(_ url:URL,hash:String?,id:String="tap-0001") throws -> BridgeResponse {
        var c=URLComponents();c.path="/v1/send";c.queryItems=[URLQueryItem(name:"path",value:url.path)]
        let h=try head("POST",path:c.string!,headers:(hash.map { "\r\nIf-Match: \"\($0)\"" } ?? "")+"\r\nX-Plain-Send: \(id)")
        return try files.send.queue.sync { try files.handle(h,body:Data()) }
    }
    func testSendRouteIsPostOnlyBehindTheSameDoor() throws {
        let door=PhoneDoor(login:"owner@example.test",host:"127.0.0.1:7494",token:"test-token")
        let good=try head("POST",path:"/v1/send?path=x")
        XCTAssertNoThrow(try door.authorize(method:"POST",path:good.path,headers:good.headers,bodySize:0))
        for key in ["host","tailscale-user-login","authorization"] {
            var headers=good.headers;headers[key]="wrong"
            XCTAssertThrowsError(try door.authorize(method:"POST",path:good.path,headers:headers,bodySize:0))
        }
        for method in ["GET","PUT"] { XCTAssertThrowsError(try door.authorize(method:method,path:good.path,headers:good.headers,bodySize:0)) }
        XCTAssertThrowsError(try door.authorize(method:"POST",path:"/v1/file?path=x",headers:good.headers,bodySize:0))
    }
    func testSendPassesTheCheckedBytesAndTheAnswerBack() throws {
        let url=try file("plan.md",Data("base <!-- note: x -->\n".utf8))
        files.send=BridgeSend(plain:try fakePlain(#"{"detail":"1 note","outcome":"sent","words":"Sent to Claude"}"#).path)
        let response=try send(url,hash:BridgeFiles.hash(try Data(contentsOf:url)))
        XCTAssertEqual(try JSONDecoder().decode(SendAnswer.self,from:response.bytes),SendAnswer(outcome:"sent",words:"Sent to Claude",detail:"1 note"))
        XCTAssertEqual(try Data(contentsOf:folder.appending(path:"stdin")),try Data(contentsOf:url))
        XCTAssertEqual(try String(contentsOf:folder.appending(path:"args"),encoding:.utf8),"--send \(url.path)\n")
    }
    func testSendRefusesPathsOutsideTheRootsAndNeedsIfMatchAndID() throws {
        files.send=BridgeSend(plain:try fakePlain(#"{"outcome":"sent","words":"x"}"#).path)
        let outside=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString+".md")
        try Data("outside".utf8).write(to:outside);defer { try? FileManager.default.removeItem(at:outside) }
        XCTAssertThrowsError(try send(outside,hash:BridgeFiles.hash(Data("outside".utf8)))) { XCTAssertEqual(($0 as? DoorError)?.status,403) }
        let url=try file()
        XCTAssertThrowsError(try send(url,hash:nil)) { XCTAssertEqual(($0 as? DoorError)?.status,428) }
        XCTAssertThrowsError(try send(url,hash:BridgeFiles.hash(Data("base\n".utf8)),id:"x")) { XCTAssertEqual(($0 as? DoorError)?.status,400) }
        XCTAssertEqual(files.send.started,0)
    }
    func testSendOfAChangedFileSendsNothing() throws {
        let url=try file()
        files.send=BridgeSend(plain:try fakePlain(#"{"outcome":"sent","words":"x"}"#).path)
        let answer=try JSONDecoder().decode(SendAnswer.self,from:try send(url,hash:BridgeFiles.hash(Data("older\n".utf8))).bytes)
        XCTAssertEqual(answer.outcome,"held");XCTAssertEqual(answer.words,"The file changed on the Mac since your save. Nothing sent.")
        XCTAssertEqual(files.send.started,0)
    }
    func testTheSameTapTwiceRunsPlainOnce() throws {
        let url=try file(),hash=BridgeFiles.hash(Data("base\n".utf8))
        files.send=BridgeSend(plain:try fakePlain(#"{"outcome":"held","uncertain":true,"words":"The Studio gave no answer: the session there may have got it."}"#).path)
        let first=try send(url,hash:hash,id:"tap-0001"),second=try send(url,hash:hash,id:"tap-0001")
        XCTAssertEqual(first.bytes,second.bytes)
        XCTAssertEqual(try JSONDecoder().decode(SendAnswer.self,from:second.bytes).uncertain,true)
        XCTAssertEqual(files.send.started,1)
        _=try send(url,hash:hash,id:"tap-0002")
        XCTAssertEqual(files.send.started,2)
    }
    func testSendWithAnOldOrMissingPlainSaysSo() throws {
        let url=try file(),hash=BridgeFiles.hash(Data("base\n".utf8))
        files.send=BridgeSend(plain:folder.appending(path:"absent").path)
        XCTAssertEqual(try JSONDecoder().decode(SendAnswer.self,from:try send(url,hash:hash,id:"tap-0003").bytes).words,"Plain isn't installed on this Mac. Nothing sent.")
        files.send=BridgeSend(plain:try fakePlain("Plain: unknown command --send. Known: --deliver",status:2).path)
        XCTAssertEqual(try JSONDecoder().decode(SendAnswer.self,from:try send(url,hash:hash,id:"tap-0004").bytes).words,"This Mac's Plain is older than its bridge: install the new Plain there. Nothing sent.")
        let slow=folder.appending(path:"slow-plain")
        try Data("#!/bin/sh\ncat >/dev/null\nsleep 5\n".utf8).write(to:slow);chmod(slow.path,0o755)
        files.send=BridgeSend(plain:slow.path,timeout:0.5)
        let late=try JSONDecoder().decode(SendAnswer.self,from:try send(url,hash:hash,id:"tap-0005").bytes)
        XCTAssertEqual(late.uncertain,true);XCTAssertEqual(late.outcome,"held")
    }
    func testEveryRouteRequiresHostLoginAndToken() throws {
        let door=PhoneDoor(login:"owner@example.test",host:"127.0.0.1:7494",token:"test-token")
        for path in ["/v1/recents","/v1/file?path=x","/v1/version?path=x"] {
            let good=try head(path:path)
            XCTAssertNoThrow(try door.authorize(method:good.method,path:good.path,headers:good.headers,bodySize:0))
            for key in ["host","tailscale-user-login","authorization"] {
                var headers=good.headers;headers[key]=nil
                XCTAssertThrowsError(try door.authorize(method:good.method,path:good.path,headers:headers,bodySize:0))
                headers[key]="wrong"
                XCTAssertThrowsError(try door.authorize(method:good.method,path:good.path,headers:headers,bodySize:0))
            }
        }
        let h=try head()
        XCTAssertThrowsError(try door.authorize(method:"GET",path:h.path,headers:h.headers,bodySize:5_000_001))
    }
    func testHTTPFramingRejectsAmbiguousLengthsAndDuplicateHeaders() throws {
        for fields in ["\r\nHost: duplicate","\r\nContent-Length: -1","\r\nContent-Length: 1\r\nContent-Length: 1","\r\nTransfer-Encoding: chunked"] {
            XCTAssertThrowsError(try head(headers:fields))
        }
        XCTAssertEqual(try head("PUT",path:"/v1/file",headers:"\r\nContent-Length: 5000001").length,5_000_001)
        XCTAssertThrowsError(try RequestHead(Data(repeating:65,count:RequestHead.maxBytes+1)))
    }
    func testPathsResolveSymlinksAndRejectEscapes() throws {
        let target=try file(),link=folder.appending(path:"link.md")
        try FileManager.default.createSymbolicLink(at:link,withDestinationURL:target)
        XCTAssertEqual(try files.resolve(link.path),target)
        XCTAssertThrowsError(try files.resolve(folder.path+"/../"+folder.lastPathComponent+"/note.md"))
        XCTAssertThrowsError(try files.resolve(target.path+"\0"))
        XCTAssertThrowsError(try files.resolve(folder.path))
        XCTAssertThrowsError(try files.resolve(folder.appending(path:"absent.md").path))
        let wrong=try file("private.txt"),wrongLink=folder.appending(path:"private.md")
        try FileManager.default.createSymbolicLink(at:wrongLink,withDestinationURL:wrong)
        XCTAssertThrowsError(try files.resolve(wrongLink.path))
        let external=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString+".md")
        try Data("outside".utf8).write(to:external);defer { try? FileManager.default.removeItem(at:external) }
        let escape=folder.appending(path:"escape.md")
        try FileManager.default.createSymbolicLink(at:escape,withDestinationURL:external)
        XCTAssertThrowsError(try files.resolve(escape.path))
        let directory=folder.appending(path:"directory.md")
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        XCTAssertThrowsError(try files.resolve(directory.path))
    }
    func testEveryPathRouteRejectsParentComponents() throws {
        _=try file("x.md")
        _=try file("sub/child.md")
        let outside=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString+".md")
        try Data("outside".utf8).write(to:outside)
        defer { try? FileManager.default.removeItem(at:outside) }
        for path in [folder.path+"/sub/../x.md",folder.path+"/../"+outside.lastPathComponent] {
            for (method,route) in [("GET","/v1/file"),("GET","/v1/version"),("PUT","/v1/file")] {
                var c=URLComponents();c.path=route;c.queryItems=[URLQueryItem(name:"path",value:path)]
                XCTAssertThrowsError(try request(head(method,path:c.string!),Data("changed".utf8))) { error in
                    XCTAssertEqual((error as? DoorError)?.status,403)
                }
            }
        }
    }
    func testExactBytesVersionAndConflict() throws {
        let original=Data([0xEF,0xBB,0xBF])+Data("# e\u{301}\r\nno final newline".utf8)
        let url=try file("with space.md",original)
        let read=try request(head(path:route(url)))
        XCTAssertEqual(read.bytes,original)
        XCTAssertEqual(read.headers["ETag"],"\"\(BridgeFiles.hash(original))\"")
        let typed=original+Data(" typed".utf8)
        let save=try head("PUT",path:route(url),headers:"\r\nIf-Match: \(BridgeFiles.hash(original))")
        XCTAssertEqual(try request(save,typed).status,200)
        XCTAssertEqual(try Data(contentsOf:url),typed)
        let conflict=try request(save,Data("wrong".utf8))
        XCTAssertEqual(conflict.status,409);XCTAssertEqual(conflict.bytes,typed)
        XCTAssertEqual(try Data(contentsOf:url),typed)
        let versionPath=route(url).replacingOccurrences(of:"/v1/file?",with:"/v1/version?")
        let version=try JSONDecoder().decode(FileVersion.self,from:request(head(path:versionPath)).bytes)
        XCTAssertEqual(version.hash,BridgeFiles.hash(typed))
        XCTAssertThrowsError(try request(head("PUT",path:route(url)),typed))
    }
    func testThreeRootsAndCanonicalIdentity() throws {
        let roots=["projects","clients",".claude/plans"].map { folder.appending(path:$0) }
        for root in roots { try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true) }
        files=BridgeFiles(roots:roots)
        for root in roots {
            let url=root.appending(path:"note %.md")
            try Data("allowed".utf8).write(to:url)
            XCTAssertEqual(try files.resolve(url.path),url)
        }
        let target=roots[0].appending(path:"note %.md"),link=roots[1].appending(path:"alias.md")
        try FileManager.default.createSymbolicLink(at:link,withDestinationURL:target)
        let response=try request(head(path:route(link)))
        XCTAssertEqual(response.headers["X-Plain-Path"]?.removingPercentEncoding,target.path)
        let outside=try file("outside.md")
        XCTAssertThrowsError(try request(head(path:route(outside))))
    }
    func testUTF8AndSizeCapOnReadAndWrite() throws {
        let invalid=try file("invalid.md",Data([0xFF]))
        XCTAssertThrowsError(try request(head(path:route(invalid))))
        let large=try file("large.md",Data(repeating:65,count:5_000_001))
        XCTAssertThrowsError(try request(head(path:route(large))))
        let valid=try file()
        let put=try head("PUT",path:route(valid),headers:"\r\nIf-Match: \(BridgeFiles.hash(Data("base\n".utf8)))")
        XCTAssertThrowsError(try request(put,Data([0xFF])))
        XCTAssertThrowsError(try request(put,Data(repeating:65,count:5_000_001)))
        XCTAssertEqual(try Data(contentsOf:valid),Data("base\n".utf8))
    }
    func testAtomicWriteKeepsPermissionsAndSymlink() throws {
        let url=try file(),link=folder.appending(path:"link.md")
        XCTAssertEqual(chmod(url.path,0o640),0)
        try FileManager.default.createSymbolicLink(at:link,withDestinationURL:url)
        let put=try head("PUT",path:route(link),headers:"\r\nIf-Match: \(BridgeFiles.hash(Data("base\n".utf8)))")
        XCTAssertEqual(try request(put,Data("new".utf8)).status,200)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath:link.path),url.path)
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath:url.path)[.posixPermissions] as? NSNumber)?.intValue,0o640)
        XCTAssertEqual(try Data(contentsOf:url),Data("new".utf8))
    }
    func testWriteRaceReturnsFreshBytesWithoutOverwritingMac() throws {
        let url=try file(),fresh=Data("Mac wrote during save".utf8)
        FileCodec.beforeSwap={ try! fresh.write(to:url,options:.atomic) }
        let put=try head("PUT",path:route(url),headers:"\r\nIf-Match: \(BridgeFiles.hash(Data("base\n".utf8)))")
        let response=try request(put,Data("phone".utf8))
        XCTAssertEqual(response.status,409);XCTAssertEqual(response.bytes,fresh)
        XCTAssertEqual(response.headers["ETag"],"\"\(BridgeFiles.hash(fresh))\"")
        XCTAssertEqual(try Data(contentsOf:url),fresh)
    }
    func testRecentsPrunesWorktreesUsesFourteenDaysAndReusesScan() throws {
        let current=try file("current.md"),old=try file("old.md")
        try FileManager.default.setAttributes([.modificationDate:Date().addingTimeInterval(-15*86400)],ofItemAtPath:old.path)
        _=try file(".worktrees/copy/current.md");_=try file("node_modules/copy.md");_=try file(".hidden.md")
        let hidden=try file(".hidden/inside.YAML")
        let alias=folder.appending(path:"alias.md")
        try FileManager.default.createSymbolicLink(at:alias,withDestinationURL:current)
        try FileManager.default.createSymbolicLink(at:folder.appending(path:"linked-directory"),withDestinationURL:hidden.deletingLastPathComponent())
        let outside=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString+".md")
        try Data().write(to:outside);defer { try? FileManager.default.removeItem(at:outside) }
        try FileManager.default.createSymbolicLink(at:folder.appending(path:"escape.md"),withDestinationURL:outside)
        let large=try file("large.md",Data(repeating:65,count:PhoneDoor.maxBody+1))
        XCTAssertTrue(FileManager.default.fileExists(atPath:large.path))
        let now=Date(),first=files.recents(now:now)
        XCTAssertEqual(Set(first.map(\.name)),["current.md",".hidden.md","inside.YAML"])
        XCTAssertEqual(first.count,3,"Aliases use canonical identity, directory symlinks are not descended")
        _=try file("fresh.md")
        XCTAssertEqual(files.recents(now:now.addingTimeInterval(14)).count,first.count)
        XCTAssertEqual(files.recents(now:now.addingTimeInterval(61)).count,first.count)
        files.scanQueue.sync {}
        XCTAssertEqual(files.recents(now:now.addingTimeInterval(62)).count,first.count+1)
        XCTAssertTrue(first.contains { $0.path == current.path })
    }
    func testWarmRecentsDoesNotWaitForRescanAndWriteQueuesFreshScan() throws {
        let url=try file(),now=Date(),first=files.recents(now:now)
        let blocked=DispatchSemaphore(value:0),release=DispatchSemaphore(value:0)
        files.scanQueue.async { blocked.signal();release.wait() }
        blocked.wait()
        defer { release.signal() }
        let returned=expectation(description:"Cached Recents returns while scan queue is blocked")
        DispatchQueue.global().async {
            for _ in 0..<3 { XCTAssertEqual(self.files.recents(now:now.addingTimeInterval(61)).count,first.count) }
            returned.fulfill()
        }
        wait(for:[returned],timeout:0.5)
        let body=Data("phone changed the size".utf8)
        let put=try head("PUT",path:route(url),headers:"\r\nIf-Match: \(BridgeFiles.hash(Data("base\n".utf8)))")
        XCTAssertEqual(try request(put,body).status,200)
        XCTAssertEqual(files.recents().first?.bytes,first.first?.bytes,"Write retains the finished list")
        release.signal()
        // The invalidated scan queues a replacement behind this first drain.
        files.scanQueue.sync {};files.scanQueue.sync {}
        XCTAssertEqual(files.recents().first?.bytes,body.count)
    }
    func testRecentsKeepsNewestFiveThousandWithoutNameLimit() throws {
        let now=Date()
        for n in 0..<5002 {
            let url=try file("docs/\(n).md",Data())
            try FileManager.default.setAttributes([.modificationDate:now.addingTimeInterval(-Double(n))],ofItemAtPath:url.path)
        }
        let result=files.recents(now:now)
        XCTAssertEqual(result.count,5000)
        XCTAssertEqual(result.first?.name,"0.md")
        XCTAssertEqual(result.last?.name,"4999.md")
    }
    func testInPlaceRaceWithFailedRollbackRetainsBothVersions() throws {
        let url=try file("recovery/note.md"),parent=url.deletingLastPathComponent()
        let handle=Darwin.open(url.path,O_RDWR)
        XCTAssertGreaterThanOrEqual(handle,0)
        defer { close(handle);chmod(parent.path,0o755) }
        FileCodec.afterSwap={
            XCTAssertEqual(pwrite(handle,"X",1,0),1)
            XCTAssertEqual(chmod(parent.path,0o555),0)
        }
        let put=try head("PUT",path:route(url),headers:"\r\nIf-Match: \(BridgeFiles.hash(Data("base\n".utf8)))")
        var retained: String?
        do { _=try request(put,Data("phone".utf8));XCTFail("Must report retained recovery") }
        catch PlainError.setAside(_,let path) { retained=path }
        chmod(parent.path,0o755)
        XCTAssertEqual(try Data(contentsOf:url),Data("phone".utf8))
        let kept=try XCTUnwrap(retained)
        let outer=URL(fileURLWithPath:kept).deletingLastPathComponent().deletingLastPathComponent()
        XCTAssertEqual(chmod(outer.path,0o700),0)
        XCTAssertEqual(try Data(contentsOf:URL(fileURLWithPath:kept)),Data("Xase\n".utf8))
    }
    func testTokenIsPrivateAndCanBeRotated() throws {
        let url=folder.appending(path:"pairing/phone-token")
        let a=try PairingToken.loadOrCreate(at:url),b=try PairingToken.loadOrCreate(at:url)
        XCTAssertEqual(a,b);XCTAssertEqual(a.count,43)
        XCTAssertNotEqual(a,try PairingToken.loadOrCreate(at:url,replace:true))
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath:url.path)[.posixPermissions] as? NSNumber)?.intValue,0o600)
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath:url.deletingLastPathComponent().path)[.posixPermissions] as? NSNumber)?.intValue,0o700)
    }
    func testLoopbackURLSessionKeepsAllAuthenticationChecks() async throws {
        let queue=DispatchQueue(label:"plain.bridge.test.http"),ready=expectation(description:"listener ready")
        let parameters=NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:7494)
        let listener=try NWListener(using:parameters)
        // URLSession supplies Host. The fixture identity matches that exact loopback authority.
        let door=PhoneDoor(login:"owner@example.test",host:"127.0.0.1:7494",token:"test-token")
        listener.stateUpdateHandler={ if case .ready=$0 { ready.fulfill() };if case .failed=$0 { ready.fulfill() } }
        listener.newConnectionHandler={ HTTPConnection($0,queue:queue,door:door,bridge:self.files).start() }
        listener.start(queue:queue);defer { listener.cancel() }
        await fulfillment(of:[ready],timeout:3)
        let url=try file()
        _=files.recents()
        let scanBlocked=DispatchSemaphore(value:0),releaseScan=DispatchSemaphore(value:0)
        files.scanQueue.async { scanBlocked.signal();releaseScan.wait() }
        scanBlocked.wait()
        do {
            defer { releaseScan.signal() }
            var request=URLRequest(url:URL(string:"http://127.0.0.1:7494"+route(url))!)
            request.timeoutInterval=0.5
            request.setValue("owner@example.test",forHTTPHeaderField:"Tailscale-User-Login")
            request.setValue("Bearer test-token",forHTTPHeaderField:"Authorization")
            let (bytes,response)=try await URLSession.shared.data(for:request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode,200)
            XCTAssertEqual(bytes,Data("base\n".utf8),"A busy scan queue cannot delay a file read")
            // Exercise the HTTP dispatch as well as the cache: requests cannot queue behind a scan.
            _=files.recents(now:Date().addingTimeInterval(61))
            request.url=URL(string:"http://127.0.0.1:7494/v1/recents")!
            let (cached,reply)=try await URLSession.shared.data(for:request)
            XCTAssertEqual((reply as? HTTPURLResponse)?.statusCode,200)
            XCTAssertEqual(try JSONDecoder().decode([RecentFile].self,from:cached).first?.path,url.path)
        }
        for (login,token,status) in [("owner@example.test","test-token",200),("wrong","test-token",403),("owner@example.test","wrong",401)] {
            var request=URLRequest(url:URL(string:"http://127.0.0.1:7494/v1/recents")!)
            request.setValue(login,forHTTPHeaderField:"Tailscale-User-Login")
            request.setValue("Bearer "+token,forHTTPHeaderField:"Authorization")
            request.setValue("gzip",forHTTPHeaderField:"Accept-Encoding")
            let (bytes,response)=try await URLSession.shared.data(for:request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode,status)
            if status == 200 {
                XCTAssertEqual((response as? HTTPURLResponse)?.value(forHTTPHeaderField:"Content-Encoding"),"gzip")
                let recents=try JSONDecoder().decode([RecentFile].self,from:bytes)
                XCTAssertEqual(recents.first?.path,url.path,"URLSession decodes gzip for existing phones")
            }
        }
    }
}
