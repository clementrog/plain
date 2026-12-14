import XCTest
import UIKit
import AVFoundation
import PlainKit
@testable import PlainPhone

/// Answers as a Mac that is not there, or as the test says.
private final class EmbedStub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var reply: (@Sendable (URLRequest)->(Int,Data,[String:String])?)?
    override class func canInit(with request:URLRequest) -> Bool { true }
    override class func canonicalRequest(for request:URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let (status,bytes,headers)=Self.reply?(request) else { client?.urlProtocol(self,didFailWithError:URLError(.cannotConnectToHost));return }
        client?.urlProtocol(self,didReceive:HTTPURLResponse(url:request.url!,statusCode:status,httpVersion:"HTTP/1.1",headerFields:headers)!,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:bytes);client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// The requests the stub Mac was sent.
private final class Asked: @unchecked Sendable {
    private let lock=NSLock();private var requests:[URLRequest]=[]
    func add(_ request:URLRequest) { lock.withLock { requests.append(request) } }
    func clear() { lock.withLock { requests=[] } }
    var all:[URLRequest] { lock.withLock { requests } }
    var count:Int { all.count }
}
/// Which version of a file the stub Mac has.
private final class Version: @unchecked Sendable {
    private let lock=NSLock();private var value="\"v1\""
    var tag:String { get { lock.withLock { value } } set { lock.withLock { value=newValue } } }
}
@MainActor
final class EmbedTests: XCTestCase {
    private var folder:URL!
    private var store:FileStore!
    private var kept:KeptFiles!
    override func setUp() async throws {
        folder=FileManager.default.temporaryDirectory.appending(path:"embed-tests-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        store=FileStore(root:folder.appending(path:"state"))
        kept=KeptFiles(root:folder.appending(path:"kept"))
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at:folder);EmbedStub.reply=nil }

    private func picture(_ width:Int,_ height:Int) -> Data {
        let format=UIGraphicsImageRendererFormat();format.scale=1
        return UIGraphicsImageRenderer(size:CGSize(width:width,height:height),format:format).pngData { context in UIColor.systemTeal.setFill();context.fill(CGRect(x:0,y:0,width:width,height:height)) }
    }
    private let note="""
    # Field notes

    Before.

    ![Wide](wide.png "A caption under it")

    Between.

    ![Small](small.png)

    ![Gone](gone.png)

    ![Flow](flow.excalidraw)

    After.

    """
    private func editor(_ source:String,_ files:[String:EmbedFile]) -> PlainPhoneEditor {
        let editor=PlainPhoneEditor(frame:CGRect(x:0,y:0,width:390,height:700))
        editor.source=source
        editor.onEmbed={ files[$0] ?? .missing }
        editor.layoutIfNeeded()
        return editor
    }
    private func until(_ seconds:TimeInterval=10,_ done:()->Bool) async {
        let end=Date().addingTimeInterval(seconds)
        while !done(),Date() < end { try? await Task.sleep(for:.milliseconds(50)) }
    }

    // MARK: The editor

    func testEmbedsTakeRoomUnderTheirLinesFittedToTheColumn() throws {
        let drawing=try Data(contentsOf:try XCTUnwrap(Bundle(for:Self.self).url(forResource:"flow",withExtension:"excalidraw",subdirectory:"samples")))
        let e=editor(note,["wide.png":.data(picture(1200,600)),"small.png":.data(picture(120,60)),"flow.excalidraw":.data(drawing)])
        let shown=e.embeds()
        XCTAssertEqual(shown.map(\.destination),["wide.png","small.png","gone.png","flow.excalidraw"])
        let column=e.bounds.width-e.textContainerInset.left-e.textContainerInset.right
        // A picture wider than the column is fitted to it, one that is smaller keeps its size.
        XCTAssertEqual(shown[0].frame.width,column,accuracy:0.5);XCTAssertEqual(shown[0].frame.height,column/2,accuracy:1)
        XCTAssertEqual(shown[0].frame.minX,e.textContainerInset.left,accuracy:0.5)
        XCTAssertEqual(shown[0].caption,"A caption under it")
        XCTAssertEqual(shown[1].frame.size.width,120,accuracy:0.5);XCTAssertEqual(shown[1].frame.size.height,60,accuracy:0.5)
        // The file that is not there has a block as wide as the column, with why.
        XCTAssertTrue(shown[2].isBlock);XCTAssertEqual(shown[2].reason,"Not found next to this note.");XCTAssertNil(shown[2].action)
        XCTAssertEqual(shown[2].frame.width,column,accuracy:0.5)
        XCTAssertFalse(shown[3].isBlock);XCTAssertLessThanOrEqual(shown[3].frame.width,column+0.5);XCTAssertGreaterThan(shown[3].frame.height,40)
        // Each is under the one before, none over another, and the text after is under the last.
        for (above,below) in zip(shown,shown.dropFirst()) { XCTAssertGreaterThanOrEqual(below.frame.minY,above.frame.maxY) }
        let after=e.caretRect(for:try XCTUnwrap(e.position(from:e.beginningOfDocument,offset:(e.source as NSString).range(of:"After.").location)))
        XCTAssertGreaterThan(after.minY,shown[3].frame.maxY)
        XCTAssertGreaterThanOrEqual(e.contentSize.height,after.maxY)
    }
    func testWhatThePhoneCannotShowSaysWhyWithItsAction() {
        let e=editor("![A](a.png)\n\n![B](b.mov)\n\n![C](c.svg)\n\n![D](d.png)\n\n![E](e.png)\n",
                     ["a.png":.unavailable(reason:"File unavailable on this iPhone",action:"Choose Folder…"),"b.mov":.unavailable(reason:"Mac not reachable",awaited:true),
                      "d.png":.tooLarge(bytes:38_000_000),"e.png":.data(Data("not a picture".utf8))])
        let shown=e.embeds()
        XCTAssertEqual(shown.map(\.reason),["File unavailable on this iPhone","Mac not reachable","SVG pictures show on the Mac only.","38 MB. Plain previews pictures up to 20 MB.","Can't be read as a picture."])
        XCTAssertEqual(shown.map(\.action),["Choose Folder…",nil,nil,nil,nil])
        XCTAssertTrue(shown.allSatisfy(\.isBlock))
        var asked:[String]=[]
        e.onEmbedAction={ asked.append($0) }
        // A web address, and a kind of file Plain does not draw, stay links.
        let plain=editor("![Web](https://example.com/a.png)\n\n![Doc](notes.txt)\n",[:])
        XCTAssertTrue(plain.embeds().isEmpty)
    }
    func testAFileThatComesLateTakesItsRoomAndTheTextInViewStays() throws {
        try lateFile(table:"| First | Second |\n| --- | --- |\n| A cell with enough words to wrap within its column on a phone. | Another cell that wraps across lines too. |\n\n")
    }
    func testAFileThatComesLateInANoteWithoutTablesKeepsTheTextInViewToo() throws {
        try lateFile(table:"A cell with no table around it.\n\n")
    }
    private func lateFile(table:String) throws {
        let long=String(repeating:"A paragraph of the note.\n\n",count:6)
        let source=long+"![Late](late.png)\n\n"+table+String(repeating:"More of the note, further down.\n\n",count:60)
        var files:[String:EmbedFile]=["late.png":.pending]
        let window=UIWindow(frame:CGRect(x:0,y:0,width:390,height:700))
        let e=PlainPhoneEditor(frame:window.bounds)
        window.addSubview(e);window.isHidden=false
        e.source=source;e.onEmbed={ files[$0] ?? .missing };e.layoutIfNeeded()
        XCTAssertTrue(e.embeds().isEmpty,"Nothing shows, and no room is taken, while the file is on its way")
        let height=e.contentSize.height
        // Reading under the embed and under a table whose cells wrap.
        let mark=(source as NSString).range(of:"More of the note, further down.",options:[],range:NSRange(location:source.utf16.count/2,length:source.utf16.count/2)).location
        e.jump(to:mark);e.layoutIfNeeded()
        // The caret is elsewhere: only the scroll says what is being read.
        let scrolled=e.contentOffset;e.selectedRange=NSRange(location:0,length:0);e.setContentOffset(scrolled,animated:false);e.layoutIfNeeded()
        func top() throws -> CGFloat { e.caretRect(for:try XCTUnwrap(e.position(from:e.beginningOfDocument,offset:mark))).minY-e.contentOffset.y }
        let before=try top()
        files["late.png"] = .data(picture(600,900))
        e.embedsChanged(["late.png"]);e.layoutIfNeeded()
        let shown=e.embeds()
        XCTAssertEqual(shown.count,1)
        XCTAssertEqual(shown[0].frame.height,525,accuracy:1,"350 pt wide, as tall as its shape")
        XCTAssertEqual(e.contentSize.height-height,shown[0].frame.height+12,accuracy:2,"The note is longer by the picture and the room under it")
        XCTAssertEqual(try top(),before,accuracy:1,"The line being read has not moved on the screen")
        RunLoop.main.run(until:Date().addingTimeInterval(0.3));e.layoutIfNeeded()
        XCTAssertEqual(try top(),before,accuracy:1,"Nor a moment later")
        // The table under it moved down whole: its row is under the picture.
        let cell=e.caretRect(for:try XCTUnwrap(e.position(from:e.beginningOfDocument,offset:(source as NSString).range(of:"A cell with").location)))
        XCTAssertGreaterThan(cell.minY,shown[0].frame.maxY)
        // It goes again: the room goes with it, the line read stays.
        files["late.png"] = .missing
        e.embedsChanged(["late.png"]);e.layoutIfNeeded()
        XCTAssertEqual(try top(),before,accuracy:1)
        XCTAssertEqual(e.embeds().first?.reason,"Not found next to this note.")
    }
    func testTheSourceShowsWhenTheCaretIsOnItsLineAndEditSourcePutsItThere() throws {
        let window=UIWindow(frame:CGRect(x:0,y:0,width:390,height:700))
        let e=PlainPhoneEditor(frame:window.bounds)
        window.addSubview(e);window.isHidden=false
        let source="Before.\n\n![Small](small.png \"Its caption\")\n\nAfter.\n"
        e.source=source;e.onEmbed={ [data=picture(120,60)] _ in .data(data) };e.isEditable=true;e.layoutIfNeeded()
        let at=(source as NSString).range(of:"![Small]").location
        func sourceWidth() -> CGFloat {
            e.layoutManager.ensureLayout(for:e.textContainer)
            return e.layoutManager.boundingRect(forGlyphRange:e.layoutManager.glyphRange(forCharacterRange:NSRange(location:at,length:8),actualCharacterRange:nil),in:e.textContainer).width
        }
        XCTAssertLessThan(sourceWidth(),2,"At rest only the picture shows")
        let rest=try XCTUnwrap(e.embeds().first).frame
        e.editSource(ofEmbedAt:at+2);e.layoutIfNeeded()
        XCTAssertEqual(e.selectedRange,NSRange(location:(source as NSString).range(of:"small.png").upperBound,length:0),"The caret is at the end of the path")
        XCTAssertGreaterThan(sourceWidth(),40,"Its Markdown shows as typed")
        let shown=try XCTUnwrap(e.embeds().first).frame
        XCTAssertEqual(shown.size,rest.size);XCTAssertEqual(shown.minY,rest.minY,accuracy:1,"The picture stays under its line")
        e.selectedRange=NSRange(location:0,length:0);e.updateFocusIfNeeded();e.layoutIfNeeded()
        e.resignFirstResponder();e.layoutIfNeeded()
        XCTAssertLessThan(sourceWidth(),2)
        // Read-only, the source is not edited.
        e.isEditable=false;e.selectedRange=NSRange(location:0,length:0)
        e.editSource(ofEmbedAt:at+2)
        XCTAssertEqual(e.selectedRange.location,0)
    }

    // MARK: Paths

    func testPathsStayInTheNotesFolder() {
        let note="/Users/me/notes/plan.md"
        XCTAssertEqual(EmbedStore.relative("shot.png",note:note),"shot.png")
        XCTAssertEqual(EmbedStore.relative("./img/a%20b.png#x",note:note),"img/a b.png")
        XCTAssertEqual(EmbedStore.relative("/Users/me/notes/img/shot.png",note:note),"img/shot.png")
        XCTAssertEqual(EmbedStore.relative("file:///Users/me/notes/shot%20one.png",note:note),"shot one.png")
        for outside in ["../shot.png","img/../../shot.png","/Users/me/other/shot.png","/Users/me/notes2/shot.png","~/shot.png","file:///etc/hosts","https://example.com/a.png",""] {
            XCTAssertNil(EmbedStore.relative(outside,note:note),outside)
        }
    }

    // MARK: A note from a Mac

    private var fixture:(note:String,mac:PairedMac) {
        get throws {
            let plan=try XCTUnwrap(ProcessInfo.processInfo.environment["PLAIN_BRIDGE_FIXTURE_PATH"],"Run ios/bin/build so the private Mac fixture is available")
            return (URL(fileURLWithPath:plan).deletingLastPathComponent().appending(path:"embeds.md").path,PairedMac(id:"fixture",name:"Test Mac",address:"http://127.0.0.1:7494",token:"plain-fixture-token"))
        }
    }
    /// Asks until the store has an answer that is not "on its way".
    private func answer(_ embeds:EmbedStore,_ destination:String) async -> EmbedFile {
        var file=embeds.file(destination)
        await until { if case .pending=file { file=embeds.file(destination);return false };return true }
        return file
    }
    private func reason(_ file:EmbedFile) -> String? { if case .unavailable(let reason,_,_)=file { return reason };return nil }
    /// The words of the block an embed gets, once the store knows. Nil when it is shown.
    private func said(_ embeds:EmbedStore,_ destination:String) async -> String? { reason(await answer(embeds,destination)) }

    func testFilesBesideAMacNoteComeThroughTheBridge() async throws {
        let (note,mac)=try fixture
        let embeds=EmbedStore(source:.mac(id:mac.id,path:note),mac:mac,client:BridgeClient(),store:store,kept:kept)
        var told:[String]=[]
        embeds.changed={ told += $0 }
        guard case .pending=embeds.file("hills@2x.png") else { return XCTFail("The first answer does not wait for the Mac") }
        let folder=URL(fileURLWithPath:note).deletingLastPathComponent()
        guard case .data(let hills)=await answer(embeds,"hills@2x.png") else { return XCTFail("The picture did not come") }
        XCTAssertEqual(hills,try Data(contentsOf:folder.appending(path:"hills@2x.png")))
        XCTAssertEqual(told,["hills@2x.png"],"The editor is told once, when it came")
        guard case .data(let flow)=await answer(embeds,"./flow.excalidraw") else { return XCTFail("The drawing did not come") }
        XCTAssertEqual(flow,try Data(contentsOf:folder.appending(path:"flow.excalidraw")))
        // Written with its whole path on the Mac, inside the note's folder: the same file.
        guard case .data(let again)=await answer(embeds,folder.appending(path:"hills@2x.png").path) else { return XCTFail("An absolute path in the folder did not come") }
        XCTAssertEqual(again,hills)
        guard case .missing=await answer(embeds,"chart.png") else { return XCTFail("A file that is not there is missing") }
        let up=await said(embeds,"../plan.png"),other=await said(embeds,"launch-notes.md")
        XCTAssertNotNil(up,"Out of the folder is not asked for")
        XCTAssertEqual(other,up,"The Mac refuses what is not an embed")
        // A movie is not fetched: it is played from the Mac.
        guard case .stream(let asset,let version)=await answer(embeds,"walk.mov") else { return XCTFail("The movie did not come as a stream") }
        XCTAssertEqual(asset.url.scheme,"plain-asset");XCTAssertFalse(version.isEmpty)
        // Checked again with nothing changed: nothing is told, the same answers stand.
        told=[];embeds.recheck()
        try await Task.sleep(for:.seconds(1))
        XCTAssertEqual(told,[],"Unchanged files, and a file still missing, tell nothing")
        // The note is renamed on the Mac: its files are no longer served under the old name, and it says so.
        let gone=EmbedStore(source:.mac(id:mac.id,path:folder.appending(path:"renamed-away.md").path),mac:mac,client:BridgeClient(),store:store,kept:kept)
        let renamed=await said(gone,"hills@2x.png")
        XCTAssertEqual(renamed,"This note is no longer available on this Mac.")
        // A Mac this phone no longer has.
        let unknown=EmbedStore(source:.mac(id:"other",path:note),mac:nil,client:BridgeClient(),store:store,kept:kept)
        XCTAssertEqual(reason(unknown.file("hills@2x.png")),"Add this Mac again in Settings.")
        // Closed, and swept as at the next launch, the notes leave none of their files on the phone.
        embeds.close();gone.close();unknown.close()
        EmbedStore.sweep()
        let left=try FileManager.default.contentsOfDirectory(atPath:FileManager.default.temporaryDirectory.path).filter { $0.hasPrefix("plain-embeds-") }
        XCTAssertEqual(left,[])
    }
    func testAMacThatDoesNotAnswerSaysSoAndComesBack() async throws {
        let config=URLSessionConfiguration.ephemeral;config.protocolClasses=[EmbedStub.self]
        let mac=PairedMac(id:"m",name:"Mac",address:"https://mac.example.ts.net",token:"t"),bytes=picture(40,20)
        let embeds=EmbedStore(source:.mac(id:"m",path:"/Users/me/notes/plan.md"),mac:mac,client:BridgeClient(session:URLSession(configuration:config)),store:store,kept:kept)
        var told:[String]=[],lost=0
        embeds.changed={ told += $0 };embeds.lostMac={ lost += 1 }
        let clip=Version()
        let served:@Sendable (URLRequest)->(Int,Data,[String:String])? = { request in
            let movie=request.url!.query!.contains("clip.mov"),all=movie ? Data(repeating:1,count:5000) : bytes,etag=movie ? clip.tag : "\"v1\""
            if request.value(forHTTPHeaderField:"If-None-Match") == etag { return (304,Data(),["ETag":etag]) }
            if let match=request.value(forHTTPHeaderField:"If-Match"),match != etag { return (412,Data(),["ETag":etag]) }
            let range=request.value(forHTTPHeaderField:"Range")!.dropFirst(6).split(separator:"-",omittingEmptySubsequences:false)
            let first=Int(range[0])!,last=min(Int(range[1]) ?? all.count-1,all.count-1)
            return (206,all.subdata(in:first..<last+1),["ETag":etag,"Content-Range":"bytes \(first)-\(last)/\(all.count)"])
        }
        // The Mac answers: a picture and a movie show.
        EmbedStub.reply=served
        guard case .data(let got)=await answer(embeds,"shot.png") else { return XCTFail("The picture did not come") }
        XCTAssertEqual(got,bytes)
        guard case .stream=await answer(embeds,"clip.mov") else { return XCTFail("The movie did not come") }
        // It stops answering, known from a request that never reached it: a file never loaded says so,
        // the picture already here stays, and the movie, which plays from the Mac, no longer offers Play.
        EmbedStub.reply={ _ in nil }
        let away=await said(embeds,"other.png")
        XCTAssertEqual(away,"Mac not reachable")
        XCTAssertEqual(lost,1)
        XCTAssertEqual(reason(embeds.file("clip.mov")),"Mac not reachable")
        XCTAssertTrue(told.contains("clip.mov"))
        guard case .data=embeds.file("shot.png") else { return XCTFail("A picture already on the phone stays") }
        // Checked while it is still away, its address answering for it this time (the tailnet's proxy,
        // with the bridge stopped): the same words, no Play, and what is shown stays.
        EmbedStub.reply={ _ in (502,Data("Bad Gateway".utf8),[:]) }
        embeds.recheck()
        XCTAssertEqual(reason(embeds.file("clip.mov")),"Mac not reachable","Play is not offered before the Mac answers")
        try await Task.sleep(for:.milliseconds(600))
        XCTAssertEqual(reason(embeds.file("clip.mov")),"Mac not reachable")
        XCTAssertEqual(reason(embeds.file("other.png")),"Mac not reachable")
        guard case .data=embeds.file("shot.png") else { return XCTFail("A picture already on the phone stays") }
        let fresh=EmbedStore(source:.mac(id:"m",path:"/Users/me/notes/plan.md"),mac:mac,client:BridgeClient(session:URLSession(configuration:config)),store:store,kept:kept)
        let gateway=await said(fresh,"new.png")
        XCTAssertEqual(gateway,"Mac not reachable","A stopped bridge is a Mac that is not there")
        // It is back: the file that never loaded loads, and the same movie plays again once the Mac has answered.
        EmbedStub.reply=served;told=[]
        embeds.recheck()
        await until { if case .stream=embeds.file("clip.mov") { return true };return false }
        guard case .stream=embeds.file("clip.mov") else { return XCTFail("The unchanged movie offers Play again") }
        await until { told.contains("other.png") }
        guard case .data=embeds.file("other.png") else { return XCTFail("The file asked for while away loads when the Mac is back") }
        // The movie is replaced on the Mac. The player asks for more of the one it knows and is told
        // so: the embed is looked for again, and what it then offers to play is the new movie.
        guard case .stream(let old,let was)=embeds.file("clip.mov") else { return XCTFail("The movie is there") }
        clip.tag="\"v2\"";told=[]
        _=try? await old.load(.duration)
        await until { told.contains("clip.mov") }
        guard case .stream(let new,let now)=embeds.file("clip.mov") else { return XCTFail("The replaced movie is offered again") }
        XCTAssertNotEqual(now,was);XCTAssertFalse(new === old)
        // Answers that are not the file's: an older Mac, a refused path, one too large, a phone no longer paired.
        for (status,headers,words) in [(404,[String:String](),"Update Plain on this Mac to see this here."),(401,[:],"Add this Mac again in Settings."),(403,[:],"Add this Mac again in Settings."),
                                       (403,["X-Plain-Asset":"note"],"This note is no longer available on this Mac.")] {
            EmbedStub.reply={ _ in (status,Data("no".utf8),headers) }
            let one=EmbedStore(source:.mac(id:"m",path:"/Users/me/notes/plan.md"),mac:mac,client:BridgeClient(session:URLSession(configuration:config)),store:store,kept:kept)
            let got=await said(one,"a.png")
            XCTAssertEqual(got,words,"\(status) \(headers)")
        }
        EmbedStub.reply={ _ in (413,Data(),["X-Plain-Asset-Size":"38000000"]) }
        let large=EmbedStore(source:.mac(id:"m",path:"/Users/me/notes/plan.md"),mac:mac,client:BridgeClient(session:URLSession(configuration:config)),store:store,kept:kept)
        guard case .tooLarge(let size)=await answer(large,"a.png") else { return XCTFail("Too large says its size") }
        XCTAssertEqual(size,38_000_000)
        // A piece that is not the one asked for is not trusted.
        EmbedStub.reply={ _ in (206,Data(repeating:0,count:10),["ETag":"\"v\"","Content-Range":"bytes 5-14/100"]) }
        let wrong=EmbedStore(source:.mac(id:"m",path:"/Users/me/notes/plan.md"),mac:mac,client:BridgeClient(session:URLSession(configuration:config)),store:store,kept:kept)
        guard case .unreadable=await answer(wrong,"a.png") else { return XCTFail("A wrong piece is not shown") }
    }
    /// Every file kept, as the test reads the folder.
    private func keptFiles() -> [URL] {
        let walk=FileManager.default.enumerator(at:kept.root,includingPropertiesForKeys:[.isRegularFileKey])
        return (walk?.allObjects as? [URL] ?? []).filter { (try? $0.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true }
    }
    func testAPictureFetchedOnceIsKeptForTheNextOpen() async throws {
        let config=URLSessionConfiguration.ephemeral;config.protocolClasses=[EmbedStub.self]
        let mac=PairedMac(id:"m",name:"Mac",address:"https://mac.example.ts.net",token:"t"),note="/Users/me/notes/plan.md"
        let client=BridgeClient(session:URLSession(configuration:config))
        let first=picture(40,20),second=picture(60,20),shot=Version()
        let asked=Asked()
        let served:@Sendable (URLRequest)->(Int,Data,[String:String])? = { request in
            asked.add(request)
            let etag=shot.tag,all=etag == "\"v1\"" ? first : second
            if request.value(forHTTPHeaderField:"If-None-Match") == etag { return (304,Data(),["ETag":etag]) }
            if let match=request.value(forHTTPHeaderField:"If-Match"),match != etag { return (412,Data(),["ETag":etag]) }
            let range=request.value(forHTTPHeaderField:"Range")!.dropFirst(6).split(separator:"-",omittingEmptySubsequences:false)
            let start=Int(range[0])!,last=min(Int(range[1]) ?? all.count-1,all.count-1)
            return (206,all.subdata(in:start..<last+1),["ETag":etag,"Content-Range":"bytes \(start)-\(last)/\(all.count)"])
        }
        EmbedStub.reply=served
        func open(_ path:String=note,mac:PairedMac=mac) -> EmbedStore { EmbedStore(source:.mac(id:mac.id,path:path),mac:mac,client:client,store:store,kept:kept) }
        // The first open fetches it.
        let one=open()
        guard case .data(let got)=await answer(one,"shot.png") else { return XCTFail("The picture did not come") }
        XCTAssertEqual(got,first);one.close()
        XCTAssertEqual(keptFiles().count,1)
        // The next open, by a new store as after the app was quit: shown at once, asked about with
        // its version, and the Mac's "same" downloads nothing.
        asked.clear()
        let two=open();var told:[String]=[];two.changed={ told += $0 }
        guard case .data(let again)=two.file("shot.png") else { return XCTFail("The kept picture is not shown at once") }
        XCTAssertEqual(again,first)
        await until { asked.count > 0 };try await Task.sleep(for:.milliseconds(300))
        XCTAssertEqual(asked.all.map { $0.value(forHTTPHeaderField:"If-None-Match") },["\"v1\""],"Asked once, with the kept version")
        XCTAssertEqual(told,[],"The same version draws nothing again")
        two.close()
        // Never shown for another note or another Mac, even of the same name.
        let otherNote=open("/Users/me/notes/other.md"),otherMac=open(mac:PairedMac(id:"n",name:"Mac",address:"https://mac.example.ts.net",token:"t"))
        guard case .pending=otherNote.file("shot.png"),case .pending=otherMac.file("shot.png") else { return XCTFail("A kept picture showed for another note or Mac") }
        otherNote.close();otherMac.close()
        // Changed on the Mac: the kept one shows first, then the new one takes its place by itself, and is kept.
        shot.tag="\"v2\""
        let three=open();told=[];three.changed={ told += $0 }
        guard case .data(let old)=three.file("shot.png") else { return XCTFail("The kept picture is not shown at once") }
        XCTAssertEqual(old,first)
        await until { told == ["shot.png"] }
        guard case .data(let new)=three.file("shot.png") else { return XCTFail("The new picture did not come") }
        XCTAssertEqual(new,second);three.close()
        asked.clear()
        let four=open()
        guard case .data(let now)=four.file("shot.png") else { return XCTFail("The new picture is not kept") }
        XCTAssertEqual(now,second)
        await until { asked.count > 0 };four.close()
        XCTAssertEqual(asked.all.first?.value(forHTTPHeaderField:"If-None-Match"),"\"v2\"")
        // The Mac does not answer: the kept picture stays.
        EmbedStub.reply={ _ in nil }
        let five=open();var lost=0;five.lostMac={ lost += 1 }
        guard case .data=five.file("shot.png") else { return XCTFail("The kept picture is not shown at once") }
        await until { lost > 0 };try await Task.sleep(for:.milliseconds(300))
        XCTAssertEqual(lost,1,"The Mac was asked, and did not answer")
        guard case .data(let away)=five.file("shot.png") else { return XCTFail("The kept picture is not shown while the Mac is away") }
        XCTAssertEqual(away,second);five.close()
        // The Mac no longer serves it, for each of its reasons: the kept copy goes, and the block says why.
        for (status,headers,words) in [(404,["X-Plain-Asset":"missing"],nil as String?),(403,["X-Plain-Asset":"refused"],"Not shown on iPhone: outside this note's folder, or a kind of file it does not show."),
                                       (413,["X-Plain-Asset-Size":"38000000"],nil),(404,["X-Plain-Asset":"note"],"This note is no longer available on this Mac.")] {
            EmbedStub.reply=served
            let fetched=open()
            _=await answer(fetched,"shot.png");fetched.close()
            XCTAssertEqual(keptFiles().count,1)
            EmbedStub.reply={ request in request.value(forHTTPHeaderField:"If-None-Match") == nil ? served(request) : (status,Data(),headers) }
            let gone=open();var told:[String]=[];gone.changed={ told += $0 }
            guard case .data=gone.file("shot.png") else { return XCTFail("The kept picture is not shown at once") }
            await until { told == ["shot.png"] }
            let shown=gone.file("shot.png")
            switch shown {
            case .missing: XCTAssertEqual(status,404)
            case .tooLarge(let bytes): XCTAssertEqual(bytes,38_000_000)
            default: XCTAssertEqual(reason(shown),words,"\(status) \(headers)")
            }
            XCTAssertEqual(keptFiles(),[],"\(status) \(headers): the kept copy goes")
            gone.close()
        }
        // A kept copy deleted while its note is open (the limit) is asked for whole, not with its version.
        EmbedStub.reply=served
        let six=open()
        _=await answer(six,"shot.png");try await Task.sleep(for:.milliseconds(300))
        guard case .data=six.file("shot.png") else { return XCTFail("The picture is not shown") }
        kept.drop(kept.place(mac:"m",note:note,path:"shot.png"))
        asked.clear();six.recheck()
        await until { if case .data=six.file("shot.png") { return asked.count > 0 };return false }
        XCTAssertNil(asked.all.first?.value(forHTTPHeaderField:"If-None-Match"))
        guard case .data(let whole)=six.file("shot.png") else { return XCTFail("The picture did not come again") }
        XCTAssertEqual(whole,second)
        XCTAssertEqual(keptFiles().count,1)
        // He removes the Mac in Settings: the open note from it asks nothing more, each embed says
        // so, and nothing kept from it is left.
        told=[];six.changed={ told += $0 }
        six.macRemoved()
        XCTAssertEqual(told,["shot.png"])
        XCTAssertEqual(reason(six.file("shot.png")),"Add this Mac again in Settings.")
        kept.drop(mac:"m");six.close()
        XCTAssertEqual(keptFiles(),[])
        // A Mac that is no longer paired at launch leaves nothing kept either.
        let last=open();_=await answer(last,"shot.png");last.close()
        XCTAssertEqual(keptFiles().count,1)
        kept.prune(keeping:["n"])
        XCTAssertEqual(keptFiles(),[])
    }
    func testAFetchCutHalfWayKeepsNothing() async throws {
        let config=URLSessionConfiguration.ephemeral;config.protocolClasses=[EmbedStub.self]
        let mac=PairedMac(id:"m",name:"Mac",address:"https://mac.example.ts.net",token:"t")
        // The first piece of a hundred bytes, then the Mac goes.
        EmbedStub.reply={ request in
            request.value(forHTTPHeaderField:"Range") == "bytes=0-" ? (206,Data(repeating:1,count:10),["ETag":"\"v1\"","Content-Range":"bytes 0-9/100"]) : nil
        }
        let embeds=EmbedStore(source:.mac(id:"m",path:"/Users/me/notes/plan.md"),mac:mac,client:BridgeClient(session:URLSession(configuration:config)),store:store,kept:kept)
        let words=await said(embeds,"shot.png")
        XCTAssertEqual(words,"Mac not reachable")
        embeds.close()
        XCTAssertEqual(keptFiles(),[])
        let again=EmbedStore(source:.mac(id:"m",path:"/Users/me/notes/plan.md"),mac:mac,client:BridgeClient(session:URLSession(configuration:config)),store:store,kept:kept)
        guard case .pending=again.file("shot.png") else { return XCTFail("Half a file was taken for a whole one") };again.close()
    }
    func testKeptFilesStayUnderTheirLimitOldestFirst() throws {
        let one=kept.place(mac:"m",note:"/a.md",path:"1.png"),two=kept.place(mac:"m",note:"/b.md",path:"2.png"),three=kept.place(mac:"m",note:"/c.md",path:"3.png")
        for (index,place) in [one,two,three].enumerated() {
            let file=folder.appending(path:"part-\(index)");try Data(repeating:7,count:100_000).write(to:file)
            XCTAssertTrue(kept.keep(file,etag:"\"v\(index)\"",at:place))
            try FileManager.default.setAttributes([.modificationDate:Date(timeIntervalSinceNow:Double(index-10))],ofItemAtPath:place.path)
        }
        // The first is used again: the second is now the one used longest ago.
        XCTAssertEqual(kept.find(one),"\"v0\"")
        kept.trim(limit:250_000)
        XCTAssertEqual(Set(keptFiles().map(\.lastPathComponent)),[one.lastPathComponent,three.lastPathComponent])
    }
    func testAMovieOnTheMacPlaysPieceByPieceAndSeeks() async throws {
        let (note,mac)=try fixture
        let embeds=EmbedStore(source:.mac(id:mac.id,path:note),mac:mac,client:BridgeClient(),store:store,kept:kept)
        guard case .stream(let asset,_)=await answer(embeds,"walk.mov") else { return XCTFail("The movie did not come as a stream") }
        let size=try XCTUnwrap(FileManager.default.attributesOfItem(atPath:URL(fileURLWithPath:note).deletingLastPathComponent().appending(path:"walk.mov").path)[.size] as? Int)
        XCTAssertGreaterThan(size,BridgeClient.assetPiece+1024*1024,"The movie is more than one answer of the bridge holds")
        let duration=try await asset.load(.duration).seconds
        XCTAssertEqual(duration,6,accuracy:0.2)
        let playable=try await asset.load(.isPlayable)
        XCTAssertTrue(playable)
        let player=AVPlayer(playerItem:AVPlayerItem(asset:asset));player.isMuted=true
        player.play()
        await until(20) { player.currentTime().seconds > 0.6 }
        XCTAssertGreaterThan(player.currentTime().seconds,0.6,"It plays: \(String(describing:player.currentItem?.error))")
        // Far into the file, past what one answer holds: it goes on from there.
        await player.seek(to:CMTime(seconds:4.5,preferredTimescale:600),toleranceBefore:.zero,toleranceAfter:.zero)
        await until(20) { player.currentTime().seconds > 5.2 }
        XCTAssertGreaterThan(player.currentTime().seconds,5.2,"It plays on after a seek: \(String(describing:player.currentItem?.error))")
        // And back to its start.
        await player.seek(to:CMTime(seconds:0.5,preferredTimescale:600),toleranceBefore:.zero,toleranceAfter:.zero)
        await until(20) { let now=player.currentTime().seconds;return now > 1 && now < 3 }
        let back=player.currentTime().seconds
        XCTAssertTrue(back > 1 && back < 3,"It plays on after a seek back: at \(back), \(String(describing:player.currentItem?.error))")
        player.pause();embeds.close()
    }

    // MARK: A note from Files

    func testFilesNoteShowsWhatIsBesideItOnceItsFolderIsChosen() async throws {
        // A folder outside the phone's own storage, as one in Files is: the fixture's, on the Mac that runs the simulator.
        let (note,_)=try fixture
        let url=URL(fileURLWithPath:note)
        let (source,_)=try await store.imported(url,inPlace:true)
        let embeds=EmbedStore(source:source,mac:nil,client:BridgeClient(),store:store,kept:kept)
        var told:[String]=[]
        embeds.changed={ told += $0 }
        // The note alone was opened: Plain may not read what is beside it, and offers to be given the folder.
        guard case .unavailable(let words,let action,_)=await answer(embeds,"hills@2x.png") else { return XCTFail("Without its folder the file is unavailable") }
        XCTAssertEqual(words,"File unavailable on this iPhone");XCTAssertEqual(action,"Choose Folder…")
        // A folder that does not hold the note is not kept, and changes nothing.
        let wrong=try await store.grant(folder,holding:source)
        XCTAssertFalse(wrong)
        let kept=await store.folders()
        XCTAssertTrue(kept.isEmpty)
        // The note's folder: its files show.
        let right=try await store.grant(url.deletingLastPathComponent(),holding:source)
        XCTAssertTrue(right)
        told=[];embeds.folderChosen()
        await until { told.contains("hills@2x.png") }
        guard case .data(let hills)=await answer(embeds,"hills@2x.png") else { return XCTFail("The picture beside the note shows") }
        XCTAssertEqual(hills,try Data(contentsOf:url.deletingLastPathComponent().appending(path:"hills@2x.png")))
        // The movie is played from its file, kept open: never copied, never reached by its path again.
        guard case .stream(let movie,_)=await answer(embeds,"walk.mov") else { return XCTFail("The movie beside the note is played from its file") }
        let length=try await movie.load(.duration).seconds
        XCTAssertEqual(length,6,accuracy:0.2)
        // Back in front with nothing changed: nothing is copied or told again.
        told=[];embeds.recheck()
        try await Task.sleep(for:.milliseconds(500))
        XCTAssertEqual(told,[])
        guard case .missing=await answer(embeds,"chart.png") else { return XCTFail("A file that is not there is missing") }
        let up=await said(embeds,"../outside.png")
        XCTAssertNotNil(up)
        embeds.close()
        // Found again at the next open, from Recents: the choice was kept.
        let later=EmbedStore(source:source,mac:nil,client:BridgeClient(),store:FileStore(root:folder.appending(path:"state")))
        guard case .data=await answer(later,"hills@2x.png") else { return XCTFail("The folder is remembered") }
        later.close()
    }
    func testSiblingsNeverLeaveTheFolderAndACopyComesAlone() async throws {
        let notes=folder.appending(path:"notes"),outside=folder.appending(path:"outside")
        for place in [notes,outside,notes.appending(path:"img")] { try FileManager.default.createDirectory(at:place,withIntermediateDirectories:true) }
        try picture(10,10).write(to:notes.appending(path:"in.png"));try picture(10,10).write(to:notes.appending(path:"img/deep.png"));try picture(10,10).write(to:outside.appending(path:"out.png"))
        try FileManager.default.createSymbolicLink(at:notes.appending(path:"link.png"),withDestinationURL:outside.appending(path:"out.png"))
        try FileManager.default.createSymbolicLink(at:notes.appending(path:"away"),withDestinationURL:outside)
        let directory=try XCTUnwrap(FileStore.directory(notes))
        func found(_ path:String) -> String {
            switch FileStore.sibling(path,in:notes,directory:directory,movie:false,known:nil,into:folder.appending(path:"copy.png")) { case .still:return "still";case .movie:return "movie";case .same:return "same";case .missing:return "missing";case .outside:return "outside";case .tooLarge:return "large";case .unreadable:return "unreadable" }
        }
        XCTAssertEqual(found("in.png"),"still");XCTAssertEqual(found("img/deep.png"),"still");XCTAssertEqual(found("absent.png"),"missing");XCTAssertEqual(found("img"),"unreadable")
        for path in ["../outside/out.png","link.png","away/out.png"] { XCTAssertEqual(found(path),"outside",path) }
        let big=notes.appending(path:"big.png")
        FileManager.default.createFile(atPath:big.path,contents:nil);let handle=try FileHandle(forWritingTo:big);try handle.truncate(atOffset:20_000_001);try handle.close()
        XCTAssertEqual(found("big.png"),"large")
        // The folder is moved and its old name becomes a link to another place: what is beside the note
        // is still what is in its folder, and nothing of the other place.
        try FileManager.default.moveItem(at:notes,to:folder.appending(path:"moved"))
        try FileManager.default.createSymbolicLink(at:notes,withDestinationURL:outside)
        XCTAssertEqual(found("in.png"),"still");XCTAssertEqual(found("out.png"),"missing")
        try FileManager.default.removeItem(at:notes);try FileManager.default.moveItem(at:folder.appending(path:"moved"),to:notes)
        // A copy on the phone came without what was beside it.
        try Data("![A](in.png)".utf8).write(to:notes.appending(path:"note.md"))
        let copy=EmbedStore(source:.copy(path:notes.appending(path:"note.md").path),mac:nil,client:BridgeClient(),store:store,kept:kept)
        guard case .unavailable(let words,let action,_)=copy.file("in.png") else { return XCTFail("A copy has no files beside it") }
        XCTAssertEqual(words,"File unavailable on this iPhone");XCTAssertNil(action)
    }
}
