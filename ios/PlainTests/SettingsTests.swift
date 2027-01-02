import XCTest
import UIKit
@testable import PlainKit
@testable import PlainPhone

@MainActor
final class SettingsTests: XCTestCase {
    private let token=String(repeating:"k",count:43)
    private var folder:URL!
    override func setUp() async throws { folder=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString) }
    override func tearDown() async throws {
        StubProtocol.reply=nil;try? FileManager.default.removeItem(at:folder);try Keychain.save([])
        PlainPhoneEditor.use(PhoneFont.system[0]);PlainPhoneEditor.useText(size:nil,traits:UITraitCollection(preferredContentSizeCategory:.large))
    }
    /// A Mac that answers each route as told: its status and its words.
    private func document(_ reply:@escaping @Sendable(String,String)->(Int,String)) -> Document {
        StubProtocol.reply={ request in
            let (status,words)=reply(request.url!.path,request.value(forHTTPHeaderField:"Authorization") ?? "")
            return (status,Data(words.utf8),[:],0)
        }
        let config=URLSessionConfiguration.ephemeral;config.protocolClasses=[StubProtocol.self]
        return Document(store:FileStore(root:folder),client:BridgeClient(session:URLSession(configuration:config)))
    }
    private nonisolated static let list=#"[{"path":"/projects/plan.md","name":"plan.md","place":"projects","modified":42,"bytes":5}]"#

    func testACodeIsReadAsTheMacWritesItAndNothingElseIs() throws {
        let code=try XCTUnwrap(PairingCode(" plain://pair?v=1&name=Cl%C3%A9ment%E2%80%99s%20M5%20%26%20co&host=studio.example.ts.net&port=7492&token=a%2Bb_-\n"))
        XCTAssertEqual(code.name,"Clément’s M5 & co");XCTAssertEqual(code.token,"a+b_-")
        XCTAssertEqual(code.address,"https://studio.example.ts.net:7492")
        for other in ["","https://example.com","plain://pair","plain://open?v=1&name=M&host=h.ts.net&port=7492&token=t","plain://pair?v=2&name=M&host=h.ts.net&port=7492&token=t",
                      "plain://pair?name=M&host=h.ts.net&port=7492&token=t","plain://pair?v=1&host=h.ts.net&port=7492&token=t","plain://pair?v=1&name=M&port=7492&token=t",
                      "plain://pair?v=1&name=M&host=h.ts.net&token=t","plain://pair?v=1&name=M&host=h.ts.net&port=7492&token=","plain://pair?v=1&name=M&host=h.ts.net&port=x&token=t",
                      "plain://pair?v=1&name=M&host=me%40other.example%2F&port=7492&token=t"] { XCTAssertNil(PairingCode(other),other) }
    }
    func testFeedbackIsANewIssueThatNamesThisBuild() throws {
        let url=try XCTUnwrap(URLComponents(url:About.feedbackURL,resolvingAgainstBaseURL:false))
        XCTAssertEqual(url.host,"github.com");XCTAssertEqual(url.path,"/clementrog/plain/issues/new")
        let title=try XCTUnwrap(url.queryItems?.first { $0.name == "title" }?.value),body=try XCTUnwrap(url.queryItems?.first { $0.name == "body" }?.value)
        XCTAssertNotNil(title.range(of:#"^Plain \d+\.\d+(\.\d+)? \([0-9a-f]{7}\) on iPhone$"#,options:.regularExpression),title)
        XCTAssertTrue(body.contains("iOS 26"),body)
    }
    /// The bytes an earlier Plain put in the Keychain, from the three typed fields.
    func testMacsPairedBeforeStayPaired() throws {
        let before=Data(#"[{"id":"A1","name":"M5 Max","address":"https:\/\/Studio.example.ts.net:7492","token":"old"}]"#.utf8)
        let macs=try JSONDecoder().decode([PairedMac].self,from:before)
        XCTAssertEqual(macs,[PairedMac(id:"A1",name:"M5 Max",address:"https://Studio.example.ts.net:7492",token:"old")])
        XCTAssertEqual(macs[0].host,"studio.example.ts.net")
        try Keychain.save(macs);XCTAssertEqual(try Keychain.load(),macs)
    }
    func testAMacsStateIsWhatItAnswers() async {
        let mac=PairedMac(name:"M5 Max",address:"https://studio.example.ts.net:7492",token:token)
        let cases:[(MacState,@Sendable(String)->(Int,String))]=[
            (.connected(folders:["~/projects","~/clients"]),{ _ in (200,#"{"folders":["~/projects","~/clients"]}"#) }),
            (.needsNewCode,{ _ in (401,"Wrong token.") }),
            // Older Plain on the Mac: no such route, whatever the token.
            (.connected(folders:nil),{ $0 == "/v1/folders" ? (404,"Not found.") : (400,"Malformed HTTP request.") }),
            (.needsNewCode,{ $0 == "/v1/folders" ? (404,"Not found.") : (401,"Wrong token.") }),
            // Another login, a bridge that stopped, something else at that address.
            (.unreachable,{ _ in (403,"Wrong Tailscale login.") }),(.unreachable,{ _ in (502,"") }),
            (.unreachable,{ _ in (401,"Sign in") }),(.unreachable,{ _ in (200,"<html>") }),(.unreachable,{ _ in (404,"") })]
        for (index,(state,reply)) in cases.enumerated() {
            let answer=await document { path,_ in reply(path) }.client.state(mac)
            XCTAssertEqual(answer,state,"\(index)")
        }
    }
    func testACodeThatDoesNotWorkKeepsNothingAndOneThatDoesAddsTheMacAndItsFiles() async throws {
        let code=try XCTUnwrap(PairingCode("plain://pair?v=1&name=M5%20Max&host=studio.example.ts.net&port=7492&token=\(token)"))
        for (status,words,failure) in [(401,"Wrong token.",PairingFailure.oldCode(name:"M5 Max")),(502,"",.noAnswer(name:"M5 Max"))] {
            let d=document { _,_ in (status,words) }
            let said=await d.pair(code)
            XCTAssertEqual(said,failure);XCTAssertTrue(d.macs.isEmpty);XCTAssertTrue(try Keychain.load().isEmpty)
        }
        let d=document { path,_ in path == "/v1/recents" ? (200,Self.list) : (200,#"{"folders":["~/projects"]}"#) }
        let said=await d.pair(code)
        XCTAssertNil(said);XCTAssertEqual(d.macs.map(\.name),["M5 Max"]);XCTAssertEqual(try Keychain.load(),d.macs)
        XCTAssertEqual(d.recents.map(\.place),["M5 Max › projects"]);XCTAssertEqual(d.macStates[d.macs[0].id],.connected(folders:["~/projects"]))
    }
    func testANewCodeTakesTheOldOnesPlaceAndOnlyOnItsOwnMac() async throws {
        let good="Bearer "+token
        let d=document { path,bearer in bearer != good ? (401,"Wrong token.") : path == "/v1/recents" ? (200,Self.list) : (200,#"{"folders":[]}"#) }
        let mac=PairedMac(id:"A1",name:"Studio",address:"https://studio.example.ts.net:7492",token:"old"),air=PairedMac(id:"B2",name:"Air",address:"https://air.example.ts.net:7492",token:"other")
        d.macs=[mac,air]
        let file=Recent(source:.mac(id:"A1",path:"/projects/plan.md"),name:"plan.md",place:"Studio › projects",modified:42)
        d.recents=[file]
        await d.check(mac);XCTAssertEqual(d.macStates["A1"],.needsNewCode)
        let wrong=await d.pair(try XCTUnwrap(PairingCode("plain://pair?v=1&name=Air&host=air.example.ts.net&port=7492&token=\(token)")),for:mac)
        XCTAssertEqual(wrong,.otherMac(wanted:"Studio"));XCTAssertEqual(d.macs,[mac,air])
        let said=await d.pair(try XCTUnwrap(PairingCode("plain://pair?v=1&name=M5%20Max&host=STUDIO.example.ts.net&port=7492&token=\(token)")),for:mac)
        XCTAssertNil(said);XCTAssertEqual(d.macs.map(\.id),["A1","B2"]);XCTAssertEqual(d.macs.map(\.name),["Studio","Air"]);XCTAssertEqual(d.macs[0].token,token)
        XCTAssertEqual(d.recents,[file]);XCTAssertEqual(d.macStates["A1"],.connected(folders:[]))
    }
    /// He opens a Mac and goes back before it answered: its screen stops asking, which says nothing of the Mac.
    func testAQuestionThatIsGivenUpLeavesTheStateAsItWas() async {
        let d=document { _,_ in (200,#"{"folders":["~/projects"]}"#) }
        let mac=PairedMac(id:"A1",name:"Studio",address:"https://studio.example.ts.net:7492",token:token)
        d.macs=[mac]
        await d.check(mac);XCTAssertEqual(d.macStates["A1"],.connected(folders:["~/projects"]))
        StubProtocol.reply={ _ in (200,Data(),[:],5) }
        let left=Task { await d.check(mac) }
        try? await Task.sleep(for:.milliseconds(100));left.cancel();await left.value
        XCTAssertEqual(d.macStates["A1"],.connected(folders:["~/projects"]))
    }
    func testFontAndSizeChangeTheLooksOfAnOpenNoteAndNothingElse() throws {
        let window=UIWindow(frame:CGRect(x:0,y:0,width:390,height:600))
        let e=PlainPhoneEditor(frame:window.bounds);window.addSubview(e);window.isHidden=false
        let text=String(repeating:"A paragraph that is long enough to wrap onto a second line of the phone.\n\n",count:40)+"## Risks\n\n| Week | Goal |\n| --- | --- |\n| 1 | Test the **build** |\n\n"+String(repeating:"More text.\n\n",count:60)
        e.source=text;e.layoutIfNeeded()
        e.undoManager?.groupsByEvent=false
        e.undoManager?.beginUndoGrouping();e.selectedRange=NSRange(location:0,length:0);e.insertText("Typed. ");e.undoManager?.endUndoGrouping()
        let typed=e.source,risks=(typed as NSString).range(of:"## Risks").location,cell=(typed as NSString).range(of:"Test the").location
        e.jump(to:risks)
        func top() -> CGFloat { e.caretRect(for:e.position(from:e.beginningOfDocument,offset:risks)!).minY-e.contentOffset.y }
        func font(_ at:Int) -> UIFont { e.textStorage.attribute(.font,at:at,effectiveRange:nil) as! UIFont }
        func mono(_ at:Int) -> Bool { font(at).fontDescriptor.symbolicTraits.contains(.traitMonoSpace) }
        let before=top()
        XCTAssertEqual(font(2).pointSize,17);XCTAssertFalse(mono(2));XCTAssertFalse(mono(cell))
        for (face,size) in [("mono",CGFloat?.none),("mono",24),("serif",12),("rounded",28),("Georgia",nil),("Menlo",17),("sans",28)] {
            PlainPhoneEditor.use(PhoneFont(face:.init(rawValue:face)));PlainPhoneEditor.useText(size:size,traits:e.traitCollection)
            e.layoutIfNeeded()
            let isMono=face == "mono" || face == "Menlo",family=font(2).familyName
            XCTAssertEqual(font(2).pointSize,size ?? 17);XCTAssertEqual(mono(2),isMono,face);XCTAssertEqual(mono(cell),isMono,face)
            XCTAssertEqual(font(cell).familyName,family,"A table too");XCTAssertEqual(family == face,["Georgia","Menlo"].contains(face),family)
            XCTAssertEqual(e.source,typed);XCTAssertEqual(e.selectedRange,NSRange(location:risks,length:0))
            XCTAssertEqual(top(),before,accuracy:2,"What is at the top stays there")
        }
        // A size of his own no longer follows the iPhone's; the iPhone's does again once he asks for it.
        PlainPhoneEditor.useText(size:nil,traits:UITraitCollection(preferredContentSizeCategory:.accessibilityExtraLarge))
        XCTAssertGreaterThan(font(2).pointSize,30)
        e.undoManager?.undo();XCTAssertEqual(e.source,text,"One undo takes back the typing, not the look")
    }
    /// The room above a title grows with the text: a note at its start stays there. Smaller text shows no blank
    /// past the end; larger text keeps the line at the top, there as anywhere else.
    func testANewSizeShowsNothingPastEitherEndOfTheNote() {
        let window=UIWindow(frame:CGRect(x:0,y:0,width:390,height:600))
        let e=PlainPhoneEditor(frame:window.bounds);window.addSubview(e);window.isHidden=false
        e.source="# Title\n\n"+String(repeating:"A paragraph that is long enough to wrap onto a second line of the phone.\n\n",count:40)+"## Last\n"
        e.layoutIfNeeded()
        for size in [CGFloat(28),12,24,17] {
            PlainPhoneEditor.useText(size:size,traits:e.traitCollection);e.layoutIfNeeded()
            XCTAssertEqual(e.contentOffset.y,-e.adjustedContentInset.top,accuracy:0.5,"start, \(size)")
        }
        e.jump(to:(e.source as NSString).length)
        for size in [CGFloat(12),28,12] {
            PlainPhoneEditor.useText(size:size,traits:e.traitCollection);e.layoutIfNeeded()
            XCTAssertLessThanOrEqual(e.contentOffset.y,max(0,e.contentSize.height-e.bounds.height)+0.5,"end, \(size)")
        }
    }
}
