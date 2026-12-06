import XCTest
import Foundation
import UIKit
import PlainKit
@testable import PlainPhone

private final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var reply: (@Sendable (URLRequest)->(Int,Data,[String:String],Double))?
    override class func canInit(with request:URLRequest) -> Bool { true }
    override class func canonicalRequest(for request:URLRequest) -> URLRequest { request }
    private let cancellation=NSLock()
    private var stopped=false
    override func startLoading() {
        let (status,bytes,headers,delay)=Self.reply!(request)
        let response=HTTPURLResponse(url:request.url!,statusCode:status,httpVersion:"HTTP/1.1",headerFields:headers)!
        DispatchQueue.global().asyncAfter(deadline:.now()+delay) { [self] in
            guard !cancellation.withLock({ stopped }) else { return }
            client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
            client?.urlProtocol(self,didLoad:bytes);client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() { cancellation.withLock { stopped=true } }
}
@MainActor
final class DocumentTests: XCTestCase {
    var folder:URL!
    var store:FileStore!
    override func setUp() async throws {
        folder=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        store=FileStore(root:folder.appending(path:"state"))
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at:folder);StubProtocol.reply=nil }
    func local(_ data:Data) throws -> Recent {
        let url=folder.appending(path:"note.md");try data.write(to:url)
        return Recent(source:.copy(path:url.path),name:"note.md",place:"On My iPhone › Plain",modified:0)
    }
    func remote(_ reply:@escaping @Sendable(URLRequest)->(Int,Data,[String:String],Double)) -> (Document,Recent) {
        StubProtocol.reply=reply
        let config=URLSessionConfiguration.ephemeral;config.protocolClasses=[StubProtocol.self]
        let d=Document(store:store,client:BridgeClient(session:URLSession(configuration:config)))
        d.macs=[PairedMac(id:"mac",name:"Test Mac",address:"https://plain.example.test:7492",token:"token")]
        return (d,Recent(source:.mac(id:"mac",path:"/projects/note.md"),name:"note.md",place:"Test Mac › projects",modified:0))
    }
    nonisolated static func file(_ bytes:Data,status:Int=200,delay:Double=0) -> (Int,Data,[String:String],Double) {
        (status,bytes,["ETag":"\"\(BridgeClient.hash(bytes))\"","X-Plain-Modified":"42"],delay)
    }
    func testRecentsKeepsSavedListThroughLoadingAndFailureThenClearsHint() async throws {
        let (d,recent)=remote { request in
            XCTAssertEqual(request.timeoutInterval,30)
            return (503,Data("Mac is unavailable".utf8),[:],0.1)
        }
        d.recents=[recent];d.recentsError="Previous failure"
        let loading=Task { await d.refresh() }
        try await Task.sleep(for:.milliseconds(20))
        XCTAssertEqual(d.recents.map(\.id),[recent.id]);XCTAssertNil(d.error);XCTAssertNil(d.recentsError)
        await loading.value
        XCTAssertEqual(d.recents.map(\.id),[recent.id]);XCTAssertNotNil(d.recentsError);XCTAssertNil(d.error)
        d.recents=[]
        await d.refresh();XCTAssertNotNil(d.recentsError,"An empty failed load must show the error")
        do { try await d.addMac(d.macs[0]);XCTFail("Add a Mac must report failure") } catch {}
        StubProtocol.reply={ request in
            XCTAssertEqual(request.timeoutInterval,30)
            let oldBridge=RemoteRecent(path:recent.source.path,name:recent.name,place:"projects",modified:42,bytes:5)
            return (200,try! JSONEncoder().encode([oldBridge]),[:],0)
        }
        await d.refresh()
        XCTAssertEqual(d.recents.map(\.id),[recent.id]);XCTAssertNil(d.recentsError)
    }
    func testRawBytesRoundTripAndExplicitSaveOnly() async throws {
        let original=Data([0xEF,0xBB,0xBF])+Data("# e\u{301}\r\nlast".utf8)
        let recent=try local(original),d=Document(store:store)
        await d.open(recent);defer { d.stopPolling() }
        XCTAssertEqual(d.bytes,original);XCTAssertTrue(d.editable)
        d.edit(d.text+" typed")
        XCTAssertEqual(try Data(contentsOf:URL(fileURLWithPath:recent.source.path)),original)
        let saved=await d.save();XCTAssertTrue(saved)
        XCTAssertEqual(try Data(contentsOf:URL(fileURLWithPath:recent.source.path)),original+Data(" typed".utf8))
        XCTAssertFalse(d.dirty)
    }
    func testCoordinatedFilesChangeMergesAndNeedsSecondSave() async throws {
        let recent=try local(Data("first\nsecond\n".utf8)),d=Document(store:store)
        await d.open(recent);defer { d.stopPolling() }
        d.edit("FIRST\nsecond\n")
        let mac=Data("first\nSECOND\n".utf8)
        try mac.write(to:URL(fileURLWithPath:recent.source.path))
        let saved=await d.save();XCTAssertFalse(saved)
        XCTAssertEqual(try Data(contentsOf:URL(fileURLWithPath:recent.source.path)),mac)
        XCTAssertTrue(d.text.contains("FIRST"));XCTAssertTrue(d.text.contains("SECOND"))
        XCTAssertTrue(d.dirty)
    }
    func test409KeepsBothVersionsAndDoesNotRetryPut() async throws {
        let base=Data("original line\n".utf8),mac=Data("Mac line\n".utf8)
        let (d,recent)=remote { request in
            XCTAssertEqual(request.timeoutInterval,10)
            return request.httpMethod == "PUT" ? Self.file(mac,status:409) : Self.file(base)
        }
        await d.open(recent);defer { d.stopPolling() }
        d.edit("My line\n")
        let saved=await d.save();XCTAssertFalse(saved)
        XCTAssertEqual(d.text,"My line\n");XCTAssertEqual(d.conflicts.count,1)
        XCTAssertEqual(d.conflicts.first?.theirs,"Mac line\n")
        XCTAssertEqual(d.base,mac);XCTAssertTrue(d.dirty)
        await d.flush()
        let recovered=await store.recovery()
        XCTAssertEqual(recovered?.draft,Data("My line\n".utf8));XCTAssertEqual(recovered?.conflicts.count,1)
    }
    func testTypingDuringSaveRetainsLaterDraft() async throws {
        let base=Data("base".utf8)
        let (d,recent)=remote { request in
            if request.httpMethod == "PUT" {
                let bytes=request.httpBody ?? Data()
                return (200,try! JSONEncoder().encode(RemoteVersion(hash:BridgeClient.hash(bytes),modified:42)),[:],0.1)
            }
            return Self.file(base)
        }
        await d.open(recent);defer { d.stopPolling() }
        d.edit("sent")
        let saving=Task { await d.save() }
        try await Task.sleep(for:.milliseconds(20))
        d.edit("sent then typed")
        let saved=await saving.value;XCTAssertFalse(saved)
        XCTAssertEqual(d.text,"sent then typed");XCTAssertEqual(d.base,Data("sent".utf8));XCTAssertTrue(d.dirty)
    }
    func testTypingDuringPollPreventsReplacement() async throws {
        let original=Data("original".utf8)
        let (d,recent)=remote { _ in Self.file(original) }
        await d.open(recent);defer { d.stopPolling() }
        StubProtocol.reply={ request in
            XCTAssertEqual(request.timeoutInterval,10)
            if request.url?.path == "/v1/version" { return (200,try! JSONEncoder().encode(RemoteVersion(hash:"changed",modified:43)),[:],0.08) }
            return Self.file(Data("Mac changed".utf8))
        }
        let poll=Task { await d.pollOnce() }
        try await Task.sleep(for:.milliseconds(20));d.edit("My draft")
        await poll.value
        XCTAssertEqual(d.text,"My draft");XCTAssertEqual(d.base,original)
    }
    func testOfflineDraftAndRestorationKeepTypedBytesReadOnly() async throws {
        let recent=try local(Data("base".utf8)),d=Document(store:store)
        await d.open(recent);d.edit("typed draft");d.selection=3;d.top=1
        try FileManager.default.removeItem(atPath:recent.source.path)
        await d.verifyCurrent();await d.flush();d.stopPolling()
        XCTAssertTrue(d.offline);XCTAssertFalse(d.editable);XCTAssertEqual(d.text,"typed draft")
        let restored=Document(store:store);await restored.start();defer { restored.stopPolling() }
        XCTAssertEqual(restored.text,"typed draft");XCTAssertTrue(restored.offline);XCTAssertEqual(restored.selection,3)
    }
    func testSecurityScopedBookmarkReadAndSave() async throws {
        let url=folder.appending(path:"provider.md");try Data("before".utf8).write(to:url)
        let (source,bytes)=try await store.imported(url,inPlace:true)
        XCTAssertEqual(bytes,Data("before".utf8))
        guard case .files=source else { return XCTFail("Must preserve Files identity") }
        _=try await store.write(Data("after".utf8),source:source,base:bytes)
        let read=try await store.read(source)
        XCTAssertEqual(read,Data("after".utf8))
    }
    func testReceivedCopyUsesUniqueNameAndRawHashAndAsksWhenAmbiguous() async throws {
        let bytes=Data("same bytes".utf8)
        let (d,first)=remote { _ in Self.file(bytes) }
        d.recents=[first]
        let incoming=folder.appending(path:"note.md");try bytes.write(to:incoming)
        let choices=await d.importURL(incoming,inPlace:false)
        XCTAssertTrue(choices.isEmpty);XCTAssertEqual(d.current?.source,first.source)
        d.stopPolling()
        let second=Recent(source:.mac(id:"mac",path:"/projects/other/note.md"),name:"note.md",place:"Test Mac › other",modified:0)
        d.recents=[first,second]
        let ambiguous=await d.importURL(incoming,inPlace:false)
        XCTAssertEqual(ambiguous.count,3,"Two Mac matches plus the durable local copy")
        try Data("different".utf8).write(to:incoming)
        let unmatched=await d.importURL(incoming,inPlace:false)
        XCTAssertTrue(unmatched.isEmpty)
        guard case .copy=d.current?.source else { return XCTFail("Mismatched copy must stay local") }
        XCTAssertEqual(d.text,"different");d.stopPolling()
    }
    func testUncachedOpenRequestsFileBeforePollingWithForegroundVerification() async throws {
        let requested=expectation(description:"Initial file request, before the three-second poll")
        let bytes=Data("uncached file".utf8)
        let (d,recent)=remote { request in
            XCTAssertEqual(request.url?.path,"/v1/file","Opening must read directly, without a version poll")
            requested.fulfill()
            return Self.file(bytes)
        }
        let cached=await store.cached(recent.source)
        XCTAssertNil(cached)
        // The scene's activation and the tap can arrive in either order during cache lookup.
        let opening=Task { await d.open(recent) }
        let foreground=Task { await d.verifyCurrent() }
        defer { d.stopPolling() }
        await fulfillment(of:[requested],timeout:0.5)
        await opening.value;await foreground.value
        XCTAssertTrue(d.loaded);XCTAssertTrue(d.verified)
        XCTAssertEqual(d.bytes,bytes)
    }

    func testCachedMacBytesStayReadOnlyUntilVerified() async throws {
        let cached=Data("cached".utf8),fresh=Data("current".utf8)
        for remoteBytes in [cached,fresh] {
            let (d,recent)=remote { _ in Self.file(remoteBytes,delay:0.1) }
            try await store.cache(CachedFile(bytes:cached,hash:BridgeClient.hash(cached),modified:1),source:recent.source)
            let opening=Task { await d.open(recent) }
            try await Task.sleep(for:.milliseconds(20))
            XCTAssertTrue(d.loaded);XCTAssertEqual(d.text,"cached");XCTAssertFalse(d.editable)
            let cachedGeneration=d.generation
            await opening.value;d.stopPolling()
            XCTAssertEqual(d.bytes,remoteBytes);XCTAssertTrue(d.editable)
            XCTAssertEqual(d.modified,42)
            if remoteBytes == cached { XCTAssertEqual(d.generation,cachedGeneration,"Identical verification must not set text or invalidate styling again") }
            else { XCTAssertGreaterThan(d.generation,cachedGeneration) }
        }
    }
    func testOldOpenCannotReplaceANewerDocument() async throws {
        let (d,first)=remote { request in
            let path=URLComponents(url:request.url!,resolvingAgainstBaseURL:false)?.queryItems?.first?.value
            return Self.file(Data((path?.contains("other") == true ? "new" : "old").utf8),delay:path?.contains("other") == true ? 0.01 : 0.1)
        }
        let other=Recent(source:.mac(id:"mac",path:"/projects/other.md"),name:"other.md",place:"Test Mac",modified:0)
        let old=Task { await d.open(first) }
        try await Task.sleep(for:.milliseconds(10));await d.open(other);await old.value;d.stopPolling()
        XCTAssertEqual(d.current?.id,other.id);XCTAssertEqual(d.text,"new");XCTAssertTrue(d.editable)
    }
    func testCloseCannotResurrectQueuedRecovery() async throws {
        let recent=try local(Data("base".utf8)),d=Document(store:store)
        await d.open(recent);d.edit("draft");await d.close()
        let recovered=await store.recovery();XCTAssertNil(recovered)
    }
    func testConflictChoiceIsUndoableAndRetainsItsBase() async throws {
        let (d,recent)=remote { request in Self.file(Data((request.httpMethod == "PUT" ? "Mac line\n" : "original line\n").utf8),status:request.httpMethod == "PUT" ? 409 : 200) }
        await d.open(recent);defer { d.stopPolling() }
        d.edit("My line\n");_=await d.save()
        let undo=UndoManager();undo.groupsByEvent=false;d.undoManager=undo
        XCTAssertEqual(d.conflicts.first?.base,"original line\n")
        d.resolve(0,takeMac:false);XCTAssertTrue(d.conflicts.isEmpty)
        undo.undo();XCTAssertEqual(d.conflicts.count,1);XCTAssertEqual(d.text,"My line\n")
        await d.flush()
        let saved=await store.recovery();XCTAssertEqual(saved?.conflicts.first?.base,"original line\n")
    }
    func testTakingMacConflictUndoesTextAndAlternativesTogether() async throws {
        let (d,recent)=remote { request in Self.file(Data((request.httpMethod == "PUT" ? "Mac line\n" : "original line\n").utf8),status:request.httpMethod == "PUT" ? 409 : 200) }
        await d.open(recent);defer { d.stopPolling() }
        let editor=PlainPhoneEditor(frame:CGRect(x:0,y:0,width:360,height:420))
        editor.source="My line\n";d.edit(editor.source)
        editor.onTextChange={ d.edit(editor.source) }
        d.applyEdits={ editor.applySourceEdits($0) }
        let undo=try XCTUnwrap(editor.undoManager);undo.groupsByEvent=false;d.undoManager=undo
        _=await d.save();undo.removeAllActions()
        d.resolve(0,takeMac:true)
        XCTAssertEqual(editor.source,"Mac line\n");XCTAssertTrue(d.conflicts.isEmpty)
        undo.undo()
        XCTAssertEqual(editor.source,"My line\n");XCTAssertEqual(d.text,editor.source)
        XCTAssertEqual(d.conflicts.first?.theirs,"Mac line\n")
        undo.redo()
        XCTAssertEqual(editor.source,"Mac line\n");XCTAssertTrue(d.conflicts.isEmpty)
    }
    func testSamplesSaveByteForByte() async throws {
        let samples=try XCTUnwrap(Bundle(for:Self.self).url(forResource:"samples",withExtension:nil))
        for file in try FileManager.default.contentsOfDirectory(at:samples,includingPropertiesForKeys:nil) where file.pathExtension == "md" {
            let bytes=try Data(contentsOf:file),recent=try local(bytes),d=Document(store:store)
            await d.open(recent);d.edit(d.text+" typed")
            let saved=await d.save();XCTAssertTrue(saved)
            XCTAssertEqual(try Data(contentsOf:URL(fileURLWithPath:recent.source.path)),bytes+Data(" typed".utf8),file.lastPathComponent)
            d.stopPolling()
        }
    }
    func testNativeSceneKeepsTheSwiftUIWindow() {
        let scene=UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        XCTAssertNotNil(IncomingFiles.shared.connectedScene)
        XCTAssertTrue(scene?.windows.contains { !$0.isHidden && $0.rootViewController != nil } == true,"Native URL handling must keep the SwiftUI scene's window")
    }
    func testEmptyFileCanBeSeenAndRestored() async throws {
        let recent=try local(Data()),d=Document(store:store)
        await d.open(recent);XCTAssertTrue(d.loaded);d.displayed();await d.flush();d.stopPolling()
        let seen=await store.seen(recent.source);XCTAssertEqual(seen,Data())
    }
    func testLoopbackOpenPollExplicitSaveAnd409() async throws {
        let path=try XCTUnwrap(ProcessInfo.processInfo.environment["PLAIN_BRIDGE_FIXTURE_PATH"],"Run ios/bin/build so the private Mac fixture is available")
        let mac=PairedMac(id:"loopback",name:"Test Mac",address:"http://127.0.0.1:7494",token:"plain-fixture-token")
        let client=BridgeClient(),d=Document(store:store,client:client)
        d.macs=[mac]
        let recent=Recent(source:.mac(id:mac.id,path:path),name:"plan.md",place:"Test Mac › projects",modified:0)
        let initial=try await client.read(mac,path:path)
        await d.open(recent);defer { d.stopPolling() }
        XCTAssertEqual(d.bytes,initial.bytes);XCTAssertTrue(d.editable)
        let rewritten=Data("Mac rewrite\n".utf8)
        _=try await client.write(mac,path:path,bytes:rewritten,hash:initial.hash)
        let start=ContinuousClock.now
        while d.bytes != rewritten,start.duration(to:.now) < .seconds(4) { try await Task.sleep(for:.milliseconds(50)) }
        XCTAssertEqual(d.bytes,rewritten,"Scheduled 3-second polling must adopt the clean rewrite")
        print("LOOPBACK: clean rewrite shown in",start.duration(to:.now))
        let typed="Phone e\u{301}\r\nno final newline"
        d.edit(typed)
        let beforeSave=try await client.read(mac,path:path)
        XCTAssertEqual(beforeSave.bytes,rewritten,"Typing must not write the Mac file")
        let concurrent=Data("Mac concurrent version\n".utf8)
        _=try await client.write(mac,path:path,bytes:concurrent,hash:beforeSave.hash)
        let saved=await d.save();XCTAssertFalse(saved)
        XCTAssertEqual(d.text,typed);XCTAssertTrue(d.dirty)
        XCTAssertEqual(d.conflicts.first?.theirs,"Mac concurrent version\n")
        let afterConflict=try await client.read(mac,path:path)
        XCTAssertEqual(afterConflict.bytes,concurrent)
        d.resolve(0,takeMac:false)
        let explicitSecondSave=await d.save();XCTAssertTrue(explicitSecondSave)
        let written=try await client.read(mac,path:path)
        XCTAssertEqual(written.bytes,Data(typed.utf8))
        let incoming=folder.appending(path:"plan.md");try written.bytes.write(to:incoming)
        let choices=await d.importURL(incoming,inPlace:false)
        XCTAssertTrue(choices.isEmpty);XCTAssertEqual(d.current?.source,recent.source)
        _=try await client.write(mac,path:path,bytes:initial.bytes,hash:written.hash)
    }
    func testSeenStoreOnlyAdvancesAfterDisplay() async throws {
        let recent=try local(Data("shown".utf8)),d=Document(store:store)
        await d.open(recent);defer { d.stopPolling() }
        let unseen=await store.seen(recent.source);XCTAssertNil(unseen)
        d.displayed();await d.flush()
        let seen=await store.seen(recent.source);XCTAssertEqual(seen,Data("shown".utf8))
    }
}
