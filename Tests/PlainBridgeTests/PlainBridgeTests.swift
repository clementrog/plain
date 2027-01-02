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
        let door=PhoneDoor(login:"owner@example.test",host:"127.0.0.1:7494",token:{ "test-token" })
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
        let door=PhoneDoor(login:"owner@example.test",host:"127.0.0.1:7494",token:{ "test-token" })
        for path in ["/v1/recents","/v1/folders","/v1/file?path=x","/v1/version?path=x"] {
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
    func testAFolderAddedOrRemovedCountsFromTheNextRequestOn() throws {
        let one=try file("one/a.md"),two=try file("two/b.md"),list=folder.appending(path:"folders.json")
        func share(_ folders:[String]) throws { try JSONEncoder().encode(SharedFolders(folders:folders)).write(to:list,options:.atomic) }
        func listed() throws -> [String] { try JSONDecoder().decode(SharedFolders.self,from:request(head(path:"/v1/folders")).bytes).folders }
        func recents() throws -> [String] { try JSONDecoder().decode([RecentFile].self,from:request(head()).bytes).map(\.name).sorted() }
        func opens(_ url:URL) throws -> Bool {
            do { _=try request(head(path:route(url)));return true }
            catch let error as DoorError { XCTAssertEqual(error.status,403);return false }
        }
        files=BridgeFiles(listed:{ SharedFolders.read(at:list) })
        // No list yet, then one that cannot be read: nothing.
        XCTAssertEqual(try listed(),[]);XCTAssertEqual(try recents(),[]);XCTAssertFalse(try opens(one))
        try share([folder.path+"/one"])
        XCTAssertEqual(try recents(),["a.md"]);XCTAssertTrue(try opens(one));XCTAssertFalse(try opens(two))
        try share([folder.path+"/two",folder.path+"/one"])
        XCTAssertEqual(try listed(),[folder.path+"/two",folder.path+"/one"],"In the Mac's order")
        XCTAssertEqual(try recents(),["a.md","b.md"],"The list is not the one from before");XCTAssertTrue(try opens(two))
        try share([folder.path+"/two"])
        XCTAssertEqual(try recents(),["b.md"]);XCTAssertFalse(try opens(one))
        // One that is gone, and words that are no folder, open nothing more.
        try share([folder.path+"/two",folder.path+"/gone","one",""])
        XCTAssertEqual(try recents(),["b.md"]);XCTAssertFalse(try opens(one))
        try FileManager.default.moveItem(at:folder.appending(path:"two"),to:folder.appending(path:"moved"))
        XCTAssertFalse(try opens(folder.appending(path:"moved/b.md")));XCTAssertEqual(try recents(),[])
        try Data("{ not a list".utf8).write(to:list)
        XCTAssertEqual(try listed(),[]);XCTAssertFalse(try opens(one))
        XCTAssertEqual(SharedFolders.path(of:"~/projects"),FileManager.default.homeDirectoryForCurrentUser.path+"/projects")
        XCTAssertNil(SharedFolders.path(of:"~other/projects"))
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
        let tokenFile=folder.appending(path:"pairing/phone-token")
        let first=try PairingToken.loadOrCreate(at:tokenFile)
        let door=PhoneDoor(login:"owner@example.test",host:"127.0.0.1:7494",token:{ try PairingToken.existing(at:tokenFile) })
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
            request.setValue("Bearer "+first,forHTTPHeaderField:"Authorization")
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
        func check(_ token:String,_ status:Int,login:String="owner@example.test") async throws {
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
        try await check(first,200)
        try await check(first,403,login:"wrong")
        try await check("wrong",401)
        let rotated=try PairingToken.loadOrCreate(at:tokenFile,replace:true)
        try await check(first,401)
        try await check(rotated,200)
        XCTAssertEqual(chmod(tokenFile.path,0o644),0)
        try await check(rotated,401)
        try FileManager.default.removeItem(at:tokenFile)
        try await check(rotated,401)
        XCTAssertFalse(FileManager.default.fileExists(atPath:tokenFile.path))
    }

    // MARK: Assets beside a note

    func assetRoute(_ note:URL,_ path:String) -> String {
        var c=URLComponents();c.path="/v1/asset";c.queryItems=[URLQueryItem(name:"doc",value:note.path),URLQueryItem(name:"path",value:path)];return c.string!
    }
    func asset(_ note:URL,_ path:String,range:String?="bytes=0-",headers:String="") throws -> BridgeResponse {
        try files.assetQueue.sync { try files.handle(head(path:assetRoute(note,path),headers:(range.map { "\r\nRange: \($0)" } ?? "")+headers),body:Data()) }
    }
    func testAssetRouteIsGetOnlyBehindTheSameDoor() throws {
        let door=PhoneDoor(login:"owner@example.test",host:"127.0.0.1:7494",token:{ "test-token" })
        let good=try head(path:"/v1/asset?doc=x&path=y")
        XCTAssertNoThrow(try door.authorize(method:"GET",path:good.path,headers:good.headers,bodySize:0))
        for key in ["host","tailscale-user-login","authorization"] {
            var headers=good.headers;headers[key]=nil
            XCTAssertThrowsError(try door.authorize(method:"GET",path:good.path,headers:headers,bodySize:0))
            headers[key]="wrong"
            XCTAssertThrowsError(try door.authorize(method:"GET",path:good.path,headers:headers,bodySize:0))
        }
        for method in ["PUT","POST","DELETE"] { XCTAssertThrowsError(try door.authorize(method:method,path:good.path,headers:good.headers,bodySize:0)) { XCTAssertEqual(($0 as? DoorError)?.status,405) } }
    }
    func testAssetIsServedBesideAndUnderItsNoteOnly() throws {
        let note=try file("notes/plan.md"),png=Data([0x89,0x50,0x4E,0x47,1,2,3])
        _=try file("notes/shot.png",png);_=try file("notes/img/Deep Shot.PNG",png);_=try file("notes/draw.excalidraw",Data("{}".utf8))
        for path in ["shot.png","./shot.png","img/Deep Shot.PNG","./img/./Deep Shot.PNG","draw.excalidraw"] {
            let response=try asset(note,path)
            XCTAssertEqual(response.status,206,path)
            XCTAssertEqual(response.bytes,path.hasSuffix("draw") ? Data("{}".utf8) : png,path)
            XCTAssertNil(response.headers["X-Plain-Asset"])
        }
        XCTAssertEqual(try asset(note,"shot.png").headers["Content-Range"],"bytes 0-6/7")
        // Not there: 404, marked as the file's own. A folder is refused as any name that is not an embed's: nothing of it is said.
        for (path,status,mark) in [("absent.png",404,"missing"),("nothere/shot.png",404,"missing"),("img",403,"refused"),("img/",403,"refused")] {
            let response=try asset(note,path)
            XCTAssertEqual(response.status,status,path);XCTAssertEqual(response.headers["X-Plain-Asset"],mark,path)
            XCTAssertFalse(String(decoding:response.bytes,as:UTF8.self).contains("Deep"),path)
        }
        _=try file("notes/img.png/inner.png",png)
        XCTAssertEqual(try asset(note,"img.png").status,404,"A folder with a picture's name is not listed")
        // A bridge without this route answers 404 too, from its door: with no mark.
        XCTAssertThrowsError(try PhoneDoor(login:"owner@example.test",host:"127.0.0.1:7494",token:{ "test-token" }).authorize(method:"GET",path:"/v1/nothing",headers:try head(path:"/v1/nothing").headers,bodySize:0)) { XCTAssertEqual(($0 as? DoorError)?.status,404) }
        // No way up or out, no hidden name, no other kind of file.
        _=try file("secret.png",png);_=try file("notes/.hidden.png",png);_=try file("notes/.git/shot.png",png)
        _=try file("notes/other.md");_=try file("notes/keys.txt");_=try file("notes/.env");_=try file("notes/plain")
        for path in ["../secret.png","img/../../secret.png",folder.path+"/notes/shot.png","~/shot.png","/etc/hosts",".hidden.png",".git/shot.png","other.md","keys.txt",".env","plain","","shot.png\0.md","..","."] {
            let response=try asset(note,path)
            XCTAssertEqual(response.status,403,"\(path)")
            XCTAssertEqual(response.headers["X-Plain-Asset"],"refused",path)
        }
        XCTAssertEqual(try asset(note,String(repeating:"a",count:1025)+".png").status,403)
    }
    func testAssetFollowsNoSymlink() throws {
        let note=try file("notes/plan.md"),png=Data([1,2,3])
        _=try file("notes/real.png",png);_=try file("notes/sub/inner.png",png);_=try file("elsewhere/out.png",png);_=try file("notes/private.md")
        func link(_ from:String,_ to:String) throws { try FileManager.default.createSymbolicLink(at:folder.appending(path:from),withDestinationURL:folder.appending(path:to)) }
        try link("notes/alias.png","notes/real.png")
        try link("notes/out.png","elsewhere/out.png")
        try link("notes/away","elsewhere")
        try link("notes/sublink","notes/sub")
        try link("notes/md.png","notes/private.md")
        for path in ["alias.png","out.png","away/out.png","sublink/inner.png","md.png"] {
            let response=try asset(note,path)
            XCTAssertEqual(response.status,403,path);XCTAssertEqual(response.headers["X-Plain-Asset"],"refused",path)
            XCTAssertTrue(response.bytes.count < 100,path)
        }
        XCTAssertEqual(try asset(note,"sub/inner.png").bytes,png)
        // The note itself may be reached through a link, as on every route: its real folder counts.
        try link("alias.md","notes/plan.md")
        XCTAssertEqual(try asset(folder.appending(path:"alias.md"),"real.png").bytes,png)
        XCTAssertEqual(try asset(folder.appending(path:"alias.md"),"elsewhere/out.png").status,404)
    }
    func testAssetNeedsANoteThePhoneCanOpen() throws {
        let png=Data([1,2,3])
        _=try file("shot.png",png)
        let outside=FileManager.default.temporaryDirectory.appending(path:"plain-outside-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:outside,withIntermediateDirectories:true);defer { try? FileManager.default.removeItem(at:outside) }
        try Data("out".utf8).write(to:outside.appending(path:"note.md"));try png.write(to:outside.appending(path:"shot.png"))
        let cases:[(URL,Int)]=[(outside.appending(path:"note.md"),403),(folder.appending(path:"gone.md"),403),(try file("data.txt"),403),
                               (try file("shot.png",png),403),(try file("binary.md",Data([0xFF])),415),(try file("large.md",Data(repeating:65,count:5_000_001)),413)]
        for (note,status) in cases {
            let response=try asset(note,"shot.png")
            XCTAssertEqual(response.status,status,note.lastPathComponent)
            XCTAssertEqual(response.headers["X-Plain-Asset"],"note","A note that is gone is not a pairing failure: \(note.lastPathComponent)")
        }
        // Renamed while open: the old path says the note is gone, the new one serves.
        let note=try file("plan.md")
        XCTAssertEqual(try asset(note,"shot.png").status,206)
        try FileManager.default.moveItem(at:note,to:folder.appending(path:"renamed.md"))
        let gone=try asset(note,"shot.png")
        XCTAssertEqual(gone.status,403);XCTAssertEqual(gone.headers["X-Plain-Asset"],"note")
        XCTAssertEqual(try asset(folder.appending(path:"renamed.md"),"shot.png").status,206)
        XCTAssertThrowsError(try files.assetQueue.sync { try files.handle(head(path:"/v1/asset?doc=\(note.path)"),body:Data()) })
        XCTAssertThrowsError(try files.assetQueue.sync { try files.handle(head(path:"/v1/asset?path=shot.png"),body:Data()) })
    }
    func testAssetSizeRangesAndVersion() throws {
        let note=try file("plan.md")
        // A picture over the preview limit is refused from its size, unread. A movie has no such limit.
        func sparse(_ name:String,_ size:Int) throws -> URL {
            let url=folder.appending(path:name)
            FileManager.default.createFile(atPath:url.path,contents:Data("head".utf8))
            let handle=try FileHandle(forWritingTo:url);try handle.truncate(atOffset:UInt64(size-4));try handle.seekToEnd();try handle.write(contentsOf:Data("tail".utf8));try handle.close()
            return url
        }
        _=try sparse("big.png",BridgeFiles.maxPreview+1)
        let big=try asset(note,"big.png")
        XCTAssertEqual(big.status,413);XCTAssertEqual(big.headers["X-Plain-Asset-Size"],"20000001");XCTAssertTrue(big.bytes.count < 100)
        _=try sparse("edge.png",BridgeFiles.maxPreview)
        XCTAssertEqual(try asset(note,"edge.png").status,206)
        let total=30_000_000,piece=BridgeFiles.maxPiece
        _=try sparse("clip.mov",total)
        // No answer holds more than one piece, whatever is asked.
        let first=try asset(note,"clip.mov")
        XCTAssertEqual(first.status,206);XCTAssertEqual(first.bytes.count,piece)
        XCTAssertEqual(first.headers["Content-Range"],"bytes 0-\(piece-1)/\(total)");XCTAssertEqual(first.bytes.prefix(4),Data("head".utf8))
        let wide=try asset(note,"clip.mov",range:"bytes=100-29999999")
        XCTAssertEqual(wide.bytes.count,piece);XCTAssertEqual(wide.headers["Content-Range"],"bytes 100-\(piece+99)/\(total)")
        let small=try asset(note,"clip.mov",range:"bytes=0-0")
        XCTAssertEqual(small.bytes,Data("h".utf8));XCTAssertEqual(small.headers["Content-Range"],"bytes 0-0/\(total)")
        let end=try asset(note,"clip.mov",range:"bytes=29999996-")
        XCTAssertEqual(end.bytes,Data("tail".utf8));XCTAssertEqual(end.headers["Content-Range"],"bytes 29999996-29999999/\(total)")
        let past=try asset(note,"clip.mov",range:"bytes=29999998-40000000")
        XCTAssertEqual(past.bytes,Data("il".utf8));XCTAssertEqual(past.headers["Content-Range"],"bytes 29999998-29999999/\(total)")
        // Walked piece by piece, the whole file comes, each piece where it was asked.
        var offset=0,pieces=0
        while offset < total {
            let part=try asset(note,"clip.mov",range:"bytes=\(offset)-")
            XCTAssertEqual(part.headers["Content-Range"],"bytes \(offset)-\(offset+part.bytes.count-1)/\(total)")
            XCTAssertLessThanOrEqual(part.bytes.count,piece)
            offset += part.bytes.count;pieces += 1
        }
        XCTAssertEqual(offset,total);XCTAssertEqual(pieces,8)
        for range in ["bytes=30000000-","bytes=-500","bytes=0-1,5-6","bytes=5-2","bytes=a-b","items=0-1","bytes=","bytes=1"] {
            let response=try asset(note,"clip.mov",range:range)
            XCTAssertEqual(response.status,416,range);XCTAssertEqual(response.headers["Content-Range"],"bytes */\(total)",range)
        }
        XCTAssertEqual(try asset(note,"clip.mov",range:nil).status,400,"A range is always asked")
        _=try file("empty.png",Data())
        let empty=try asset(note,"empty.png")
        XCTAssertEqual(empty.status,416);XCTAssertEqual(empty.headers["Content-Range"],"bytes */0")
        // The version: the same while the file is, another once it is rewritten. It is not read to make it.
        let shot=try file("shot.png",Data("one".utf8))
        let etag=try XCTUnwrap(try asset(note,"shot.png").headers["ETag"])
        XCTAssertEqual(try asset(note,"shot.png",range:"bytes=1-1").headers["ETag"],etag)
        let same=try asset(note,"shot.png",headers:"\r\nIf-None-Match: \(etag)")
        XCTAssertEqual(same.status,304);XCTAssertTrue(same.bytes.isEmpty);XCTAssertEqual(same.headers["ETag"],etag)
        XCTAssertEqual(try asset(note,"shot.png",headers:"\r\nIf-Match: \(etag)").status,206)
        try Data("another".utf8).write(to:shot)
        let changed=try asset(note,"shot.png",headers:"\r\nIf-None-Match: \(etag)")
        XCTAssertEqual(changed.status,206);XCTAssertEqual(changed.bytes,Data("another".utf8));XCTAssertNotEqual(changed.headers["ETag"],etag)
        let stale=try asset(note,"shot.png",headers:"\r\nIf-Match: \(etag)")
        XCTAssertEqual(stale.status,412);XCTAssertTrue(stale.bytes.count < 100)
    }
    func testAssetSlotIsHeldUntilTheAnswerIsSentWhileSavesGoOn() async throws {
        let queue=DispatchQueue(label:"plain.bridge.test.assets"),ready=expectation(description:"listener ready")
        let parameters=NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:7494)
        parameters.allowLocalEndpointReuse=true
        let listener=try NWListener(using:parameters)
        let door=PhoneDoor(login:"owner@example.test",host:"127.0.0.1:7494",token:{ "test-token" })
        listener.stateUpdateHandler={ if case .ready=$0 { ready.fulfill() };if case .failed=$0 { ready.fulfill() } }
        listener.newConnectionHandler={ HTTPConnection($0,queue:queue,door:door,bridge:self.files).start() }
        listener.start(queue:queue);defer { listener.cancel() }
        await fulfillment(of:[ready],timeout:3)
        let note=try file("plan.md"),png=Data(repeating:7,count:1000)
        _=try file("shot.png",png)
        func get(_ route:String,token:String="test-token",headers:[String:String]=[:],timeout:TimeInterval=3) async throws -> (Data,HTTPURLResponse) {
            var request=URLRequest(url:URL(string:"http://127.0.0.1:7494"+route)!)
            request.timeoutInterval=timeout
            request.setValue("owner@example.test",forHTTPHeaderField:"Tailscale-User-Login")
            request.setValue("Bearer "+token,forHTTPHeaderField:"Authorization")
            for (name,value) in headers { request.setValue(value,forHTTPHeaderField:name) }
            let (bytes,response)=try await URLSession(configuration:.ephemeral).data(for:request)
            return (bytes,try XCTUnwrap(response as? HTTPURLResponse))
        }
        let shot=assetRoute(note,"shot.png")
        let (bytes,first)=try await get(shot,headers:["Range":"bytes=0-"])
        XCTAssertEqual(first.statusCode,206);XCTAssertEqual(bytes,png)
        XCTAssertEqual(first.value(forHTTPHeaderField:"Content-Range"),"bytes 0-999/1000")
        let etag=try XCTUnwrap(first.value(forHTTPHeaderField:"ETag"))
        let (none,same)=try await get(shot,headers:["Range":"bytes=0-","If-None-Match":etag])
        XCTAssertEqual(same.statusCode,304);XCTAssertTrue(none.isEmpty)
        XCTAssertNil(same.value(forHTTPHeaderField:"Content-Length"),"A 304 says nothing of the file's length")
        let (_,refused)=try await get(assetRoute(note,"../shot.png"),headers:["Range":"bytes=0-"])
        XCTAssertEqual(refused.statusCode,403);XCTAssertEqual(refused.value(forHTTPHeaderField:"X-Plain-Asset"),"refused")
        let (_,wrong)=try await get(shot,token:"wrong",headers:["Range":"bytes=0-"])
        XCTAssertEqual(wrong.statusCode,401);XCTAssertNil(wrong.value(forHTTPHeaderField:"X-Plain-Asset"),"The door's refusal is not the path's")
        // While one answer has not left, the next asset waits, and the note is still read and saved.
        let release=files.holdAssetSlot()
        do { _=try await get(shot,headers:["Range":"bytes=0-"],timeout:0.5);XCTFail("An asset was read while the slot was held") }
        catch { XCTAssertEqual((error as? URLError)?.code,.timedOut) }
        let (text,read)=try await get(route(note))
        XCTAssertEqual(read.statusCode,200);XCTAssertEqual(text,Data("base\n".utf8))
        var save=URLRequest(url:URL(string:"http://127.0.0.1:7494"+route(note))!)
        save.httpMethod="PUT";save.httpBody=Data("saved\n".utf8)
        save.setValue("owner@example.test",forHTTPHeaderField:"Tailscale-User-Login");save.setValue("Bearer test-token",forHTTPHeaderField:"Authorization")
        save.setValue("\"\(BridgeFiles.hash(Data("base\n".utf8)))\"",forHTTPHeaderField:"If-Match")
        let (_,saved)=try await URLSession(configuration:.ephemeral).data(for:save)
        XCTAssertEqual((saved as? HTTPURLResponse)?.statusCode,200)
        XCTAssertEqual(try Data(contentsOf:note),Data("saved\n".utf8))
        release();release()
        // Freed once, however often it is said. The request that timed out gave its own slot back too.
        for _ in 0..<3 { let again=try await get(shot,headers:["Range":"bytes=0-"]);XCTAssertEqual(again.1.statusCode,206) }
        // A phone that hangs up before its answer leaves does not keep the slot.
        let hasty=NWConnection(host:"127.0.0.1",port:7494,using:.tcp),sent=expectation(description:"sent")
        hasty.start(queue:queue)
        hasty.send(content:Data("GET \(shot) HTTP/1.1\r\nHost: 127.0.0.1:7494\r\nTailscale-User-Login: owner@example.test\r\nAuthorization: Bearer test-token\r\nRange: bytes=0-\r\n\r\n".utf8),completion:.contentProcessed { _ in hasty.cancel();sent.fulfill() })
        await fulfillment(of:[sent],timeout:3)
        let after=try await get(shot,headers:["Range":"bytes=0-"])
        XCTAssertEqual(after.1.statusCode,206)
    }
}
