import XCTest
import UIKit
import PlainKit
@testable import PlainPhone

@MainActor
final class NoteTests:XCTestCase {
    private var window:UIWindow!
    private var host:UIViewController!
    private var editor:PlainPhoneEditor!
    override func setUp() async throws {
        let scene=try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window=UIWindow(windowScene:scene);host=UIViewController();window.rootViewController=host
        editor=PlainPhoneEditor(frame:CGRect(x:0,y:0,width:402,height:700));host.view.addSubview(editor);window.makeKeyAndVisible()
    }
    override func tearDown() async throws { host.dismiss(animated:false);editor.resignFirstResponder();window.isHidden=true;window=nil;host=nil;editor=nil }
    private func startNote(_ typed:String) async throws -> UITextField {
        editor.addNote()
        try await Task.sleep(for:.milliseconds(400))
        let sheet=try XCTUnwrap(host.presentedViewController)
        func input(_ view:UIView)->UITextField? {
            if let field=view as? UITextField,field.accessibilityIdentifier == "note-input" { return field }
            return view.subviews.compactMap { input($0) }.first
        }
        let field=try XCTUnwrap(input(sheet.view));field.text=typed
        return field
    }
    private func submit(_ typed:String) async throws {
        let field=try await startNote(typed)
        _=field.delegate?.textFieldShouldReturn?(field)
        try await Task.sleep(for:.milliseconds(350))
    }
    func testFailedNoteKeepsDraftAndOffersCopy() async throws {
        editor.source="Draft";editor.selectedRange=NSRange(location:0,length:5)
        let field=try await startNote("keep these words")
        let sheet=try XCTUnwrap(host.presentedViewController)
        editor.isEditable=false
        _=field.delegate?.textFieldShouldReturn?(field)
        XCTAssertFalse(sheet.isBeingDismissed);XCTAssertEqual(editor.source,"Draft")
        func copyButton(_ view:UIView)->UIButton? {
            if let button=view as? UIButton,button.currentTitle == "Copy" { return button }
            return view.subviews.compactMap { copyButton($0) }.first
        }
        let copy=try XCTUnwrap(copyButton(sheet.view))
        XCTAssertFalse(copy.isHidden);copy.sendActions(for:.touchUpInside)
        XCTAssertEqual(UIPasteboard.general.string,"keep these words")
        editor.isEditable=true;editor.source="Another draft"
        _=field.delegate?.textFieldShouldReturn?(field)
        XCTAssertFalse(sheet.isBeingDismissed);XCTAssertEqual(editor.source,"Another draft")
        XCTAssertEqual(field.text,"keep these words")
    }
    func testWordNoteUsesMacBytesAndOneUndo() async throws {
        editor.source="A quiet first build.\n";editor.selectedRange=NSRange(location:2,length:5)
        try await submit("  shorter\nplease  ")
        XCTAssertEqual(editor.source,"A quiet<!-- note: \"quiet\": shorter please --> first build.\n")
        editor.undoManager?.undo();XCTAssertEqual(editor.source,"A quiet first build.\n")
    }
    func testCodeLineNoteUsesMacPrefixAndPreservesCode() async throws {
        let source="```sh\nnpm run build\nnpm run preview\n```\n"
        editor.source=source;editor.selectedRange=(source as NSString).range(of:"npm run preview")
        try await submit("check this")
        XCTAssertEqual(editor.source,"<!-- note: line 2: check this -->\n"+source)
    }
    func testTableNoteUsesMacPlacement() async throws {
        let source="| A | B |\n| --- | --- |\n| one | two |\n"
        editor.source=source;editor.selectedRange=(source as NSString).range(of:"two")
        try await submit("a | b")
        XCTAssertEqual(editor.source,"| A | B |\n| --- | --- |\n| one | two<!-- note: \"two\": a \\| b --> |\n")
        editor.undoManager?.undo();XCTAssertEqual(editor.source,source)
    }
    func testFormatCommandsUseMarkdownAndOneUndo() {
        UIPasteboard.general.string=nil
        for (command,expected) in [({ self.editor.bold() },"A **quiet** build"),({ self.editor.italic() },"A *quiet* build"),({ self.editor.strikethrough() },"A ~~quiet~~ build"),({ self.editor.makeLink() },"A [quiet]() build")] {
            editor.source="A quiet build";editor.selectedRange=NSRange(location:2,length:5)
            command();XCTAssertEqual(editor.source,expected)
            editor.undoManager?.undo();XCTAssertEqual(editor.source,"A quiet build")
        }
    }
    func testUndoCommandKeepsEarlierTyping() async throws {
        editor.source="A quiet build";editor.selectedRange=NSRange(location:13,length:0)
        editor.becomeFirstResponder();editor.insertText(" typed")
        try await Task.sleep(for:.milliseconds(100))
        editor.selectedRange=NSRange(location:2,length:5);editor.bold()
        editor.undoManager?.undo()
        XCTAssertEqual(editor.source,"A quiet build typed")
        editor.selectedRange=NSRange(location:2,length:5)
        try await submit("check this")
        editor.undoManager?.undo()
        XCTAssertEqual(editor.source,"A quiet build typed")
    }
    func testAddNoteSavedThroughBridgeKeepsEveryByte() async throws {
        let path=try XCTUnwrap(ProcessInfo.processInfo.environment["PLAIN_BRIDGE_FIXTURE_PATH"])
        let mac=PairedMac(id:"notes",name:"Test Mac",address:"http://127.0.0.1:7494",token:"plain-fixture-token")
        let client=BridgeClient(),initial=try await client.read(mac,path:path)
        let original="A café<!-- note: existing --> first build.\r\n"
        let prepared=try await client.write(mac,path:path,bytes:Data(original.utf8),hash:initial.hash)
        let folder=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        let d=Document(store:FileStore(root:folder),client:client);d.macs=[mac]
        await d.open(Recent(source:.mac(id:mac.id,path:path),name:"plan.md",place:"Test Mac",modified:0))
        defer { d.stopPolling();try? FileManager.default.removeItem(at:folder) }
        editor.source=d.text;editor.selectedRange=(d.text as NSString).range(of:"first")
        try await submit("new note")
        d.edit(editor.source)
        let before=try await client.read(mac,path:path);XCTAssertEqual(before.bytes,Data(original.utf8))
        let saved=await d.save();XCTAssertTrue(saved)
        let written=try await client.read(mac,path:path)
        XCTAssertEqual(written.bytes,Data("A café<!-- note: existing --> first<!-- note: \"first\": new note --> build.\r\n".utf8))
        _=try await client.write(mac,path:path,bytes:initial.bytes,hash:written.hash)
        XCTAssertNotEqual(prepared.hash,written.hash)
    }
    func testFilesNoteSaveWritesOriginalURL() async throws {
        let folder=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:folder) }
        let url=folder.appending(path:"from-files.md")
        let original="A first build.\r\n"
        try Data(original.utf8).write(to:url)
        let document=Document(store:FileStore(root:folder.appending(path:"state")))
        _=await document.importURL(url,inPlace:true)
        defer { document.stopPolling() }
        XCTAssertTrue(document.editable)
        guard case .files=document.current?.source else { return XCTFail("Keep the provider bookmark") }
        editor.source=document.text;editor.isEditable=document.editable
        editor.selectedRange=(original as NSString).range(of:"first build")
        try await submit("check this")
        document.edit(editor.source)
        XCTAssertTrue(document.dirty)
        XCTAssertEqual(try Data(contentsOf:url),Data(original.utf8),"Wait for explicit Save")
        let saved=await document.save();XCTAssertTrue(saved)
        XCTAssertEqual(try Data(contentsOf:url),Data("A first build<!-- note: \"first build\": check this -->.\r\n".utf8))
        XCTAssertFalse(document.dirty)
    }
    func testYAMLAndInlineCodeDoNotAcceptNotes() {
        editor.isYAML=true;editor.source="title: hello";editor.selectedRange=NSRange(location:4,length:0);XCTAssertFalse(editor.canAddNote)
        editor.isYAML=false;editor.source="A `quiet` build";editor.selectedRange=NSRange(location:5,length:0);XCTAssertFalse(editor.canAddNote)
    }
}
