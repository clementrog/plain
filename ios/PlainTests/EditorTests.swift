import XCTest
import UIKit
import PlainKit
@testable import PlainPhone

@MainActor
final class EditorTests: XCTestCase {
    private let sample = """
    # Table proof

    | First | Second |
    | --- | --- |
    | First cell has several words that need to wrap within its column. | Second cell also has enough words to wrap across several lines. |
    | Short | Last row |

    After the table.
    """
    private func editor() -> PlainPhoneEditor {
        let editor=PlainPhoneEditor(frame:CGRect(x:0,y:0,width:360,height:420))
        editor.source=sample
        editor.layoutIfNeeded()
        editor.layoutManager.ensureLayout(for:editor.textContainer)
        return editor
    }
    private func caret(_ offset: Int, in editor: PlainPhoneEditor) -> CGRect {
        editor.caretRect(for:editor.position(from:editor.beginningOfDocument,offset:offset)!)
    }
    func testContentsJumpPlacesHeadingAtTopAndClampsAtEnd() {
        let e=editor()
        e.source=String(repeating:"A paragraph.\n\n",count:35)+"## Risks\n\n"+String(repeating:"More text.\n\n",count:60)
        e.layoutIfNeeded()
        let at=(e.source as NSString).range(of:"## Risks").location
        e.jump(to:at)
        XCTAssertEqual(caret(at,in:e).minY-e.contentOffset.y,e.adjustedContentInset.top,accuracy:1)
        e.jump(to:e.source.utf16.count)
        XCTAssertLessThanOrEqual(e.contentOffset.y,e.contentSize.height-e.bounds.height+e.adjustedContentInset.bottom+1)
    }
    func testEditMenuOffersNotesOnlyAtAllowedPositionsAndReadOnlyReason() throws {
        let e=editor();e.source="A quiet first build.\n";e.selectedRange=NSRange(location:2,length:5)
        func actions(_ menu:UIMenu) -> [UIAction] {
            menu.children.flatMap { element -> [UIAction] in
                if let action=element as? UIAction { return [action] }
                return (element as? UIMenu).map(actions) ?? []
            }
        }
        func menu() throws -> [UIAction] { actions(try XCTUnwrap(e.textView(e,editMenuForTextIn:e.selectedRange,suggestedActions:[]))) }
        XCTAssertEqual(try menu().map(\.title),["Bold","Italic","Link","Add Note","Strikethrough"])
        e.isYAML=true
        XCTAssertFalse(try menu().contains { $0.title == "Add Note" })
        e.isYAML=false;e.isEditable=false;e.readOnlyReason="Read-only: Mac offline"
        let readonly=try menu()
        XCTAssertEqual(readonly.map(\.title),["Read-only: Mac offline"])
        XCTAssertTrue(readonly[0].attributes.contains(.disabled))
    }
    func testSamplesKeepRawBytesThroughStylingRevealEditAndUndo() throws {
        let folder=try XCTUnwrap(Bundle(for:Self.self).url(forResource:"samples",withExtension:nil))
        let files=try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil).filter { $0.pathExtension == "md" }
        XCTAssertEqual(files.count,7)
        for file in files {
            let original=try Data(contentsOf:file)
            let raw=try RawText(original)
            let e=PlainPhoneEditor(frame:CGRect(x:0,y:0,width:360,height:800))
            e.source=raw.text;e.layoutIfNeeded()
            e.selectedRange=NSRange(location:e.source.utf16.count,length:0)
            XCTAssertEqual(Data(e.source.utf8),Data(raw.text.utf8),file.lastPathComponent)
            XCTAssertNotNil(e.undoManager)
            XCTAssertFalse(e.undoManager?.canUndo ?? true,"Styling/reveal cannot create an undo step")
            e.undoManager?.groupsByEvent=false
            e.undoManager?.beginUndoGrouping();e.insertText(" typed");e.undoManager?.endUndoGrouping()
            var edited=raw;edited.text=e.source
            XCTAssertEqual(edited.bytes,original+Data(" typed".utf8),file.lastPathComponent)
            e.undoManager?.undo()
            var restored=raw;restored.text=e.source
            XCTAssertEqual(restored.bytes,original,file.lastPathComponent)
        }
    }
    func testKeyBarIndentAndOutdentMatchTheirOrderAndActions() throws {
        let e=PlainPhoneEditor(frame:CGRect(x:0,y:0,width:402,height:420))
        e.source="paragraph";e.selectedRange=NSRange(location:0,length:0)
        _=e.becomeFirstResponder()
        defer { e.resignFirstResponder() }
        let row=try XCTUnwrap(e.inputAccessoryView?.subviews.compactMap { $0 as? UIStackView }.first)
        let keys=row.arrangedSubviews.compactMap { $0 as? UIButton }
        XCTAssertEqual(keys.map(\.accessibilityLabel),["Indent","Outdent","Task","Heading","Code block","Table","Hide keyboard"])
        keys[0].sendActions(for:.touchUpInside)
        XCTAssertEqual(e.source,"    paragraph","The first, right-arrow key must indent")
        keys[1].sendActions(for:.touchUpInside)
        XCTAssertEqual(e.source,"paragraph","The second, left-arrow key must outdent")
    }

    func testAccessoryTaskAndStylingUndoAsOneEdit() {
        let e=editor()
        let original=e.source
        e.selectedRange=NSRange(location:(original as NSString).range(of:"After the table").location,length:0)
        e.undoManager?.groupsByEvent=false
        e.insertTask()
        XCTAssertTrue(e.source.contains("- [ ] After the table"))
        e.undoManager?.undo()
        XCTAssertEqual(Data(e.source.utf8),Data(original.utf8))
    }
    func testTableColumnsShareTopAndWrapInsideTheirWidths() {
        let e=editor(), s=sample as NSString
        let first=s.range(of:"First cell").location, second=s.range(of:"Second cell").location
        let a=caret(first,in:e), b=caret(second,in:e)
        XCTAssertEqual(a.minY,b.minY,accuracy:2,"Both cells must start at the same row top")
        XCTAssertGreaterThan(b.minX,a.minX+50)
        XCTAssertEqual((e.textStorage.attribute(.font,at:first,effectiveRange:nil) as? UIFont)?.pointSize,15)
        let cell=NSRange(location:first,length:NSMaxRange(s.range(of:"column."))-first)
        let glyphs=e.layoutManager.glyphRange(forCharacterRange:cell,actualCharacterRange:nil)
        e.layoutManager.enumerateLineFragments(forGlyphRange:glyphs) { _,_,_,fragment,_ in
            let characters=NSIntersectionRange(e.layoutManager.characterRange(forGlyphRange:fragment,actualGlyphRange:nil),cell)
            var start=characters.location
            while start < NSMaxRange(characters),[9,32].contains(s.character(at:start)) { start += 1 }
            if start < NSMaxRange(characters) { XCTAssertEqual(self.caret(start,in:e).minX,a.minX,accuracy:1,"Wrapped cell text must keep the first line's inset") }
        }
        let end=caret(s.range(of:"several lines.").location,in:e)
        XCTAssertGreaterThan(end.minY,b.minY)
        let after=caret(s.range(of:"After the table").location,in:e)
        XCTAssertGreaterThan(after.minY,end.maxY)
        XCTAssertEqual(Data(e.source.utf8),Data(sample.utf8))
    }
    func testTypingGrowsRowAndKeepsFollowingTextBelowIt() {
        let e=editor(), s=sample as NSString
        let position=s.range(of:"First cell").location
        let before=caret(s.range(of:"After the table").location,in:e)
        e.selectedRange=NSRange(location:position,length:0)
        let inserted=String(repeating:"more words ",count:12)
        e.insertText(inserted)
        e.layoutManager.ensureLayout(for:e.textContainer)
        let after=caret((e.source as NSString).range(of:"After the table").location,in:e)
        XCTAssertGreaterThan(after.minY,before.minY)
        XCTAssertEqual(e.source,(sample as NSString).replacingCharacters(in:NSRange(location:position,length:0),with:inserted))
    }
    func testMarkedTextHasCellGeometryAndCommitsAsTyped() {
        let e=editor(), s=sample as NSString
        let rowTop=caret(s.range(of:"First cell").location,in:e).minY
        e.selectedRange=NSRange(location:s.range(of:"Second cell").location,length:0)
        e.setMarkedText("composing ",selectedRange:NSRange(location:10,length:0))
        XCTAssertNotNil(e.markedTextRange)
        if let range=e.markedTextRange {
            let rect=e.firstRect(for:range)
            XCTAssertGreaterThan(rect.width,0)
            XCTAssertGreaterThan(rect.minX,100)
            let drawnRowTop=caret(s.range(of:"First cell").location,in:e).minY
            XCTAssertEqual(drawnRowTop,rowTop,accuracy:2)
            XCTAssertEqual(rect.minY,drawnRowTop,accuracy:2,"Composition must stay at the drawn cell's row top")
        }
        e.unmarkText()
        XCTAssertEqual(Data(e.source.utf8),Data(s.replacingCharacters(in:NSRange(location:s.range(of:"Second cell").location,length:0),with:"composing ").utf8))
    }
    func testNativeTapSelectionAndVerticalMovementStayInCells() {
        let e=editor(), s=sample as NSString
        let offset=s.range(of:"Second cell").location
        let start=e.position(from:e.beginningOfDocument,offset:offset)!
        let rect=e.caretRect(for:start)
        let hit=e.closestPosition(to:CGPoint(x:rect.midX+1,y:rect.midY))!
        XCTAssertLessThanOrEqual(abs(e.offset(from:e.beginningOfDocument,to:hit)-offset),1)
        let down=e.position(from:start,in:.down,offset:1)!
        let downRect=e.caretRect(for:down)
        XCTAssertGreaterThan(downRect.minY,rect.minY)
        XCTAssertGreaterThan(downRect.minX,100,"Down must stay in the second column")
        let end=e.position(from:start,offset:11)!
        let range=e.textRange(from:start,to:end)!
        let selection=e.selectionRects(for:range)
        XCTAssertFalse(selection.isEmpty)
        XCTAssertTrue(selection.allSatisfy { $0.rect.minX > 100 },"Selection must follow the second cell")
        let last=e.position(from:e.beginningOfDocument,offset:s.range(of:"column.").location+5)!
        let next=e.position(from:last,in:.down,offset:1)!
        XCTAssertGreaterThanOrEqual(e.offset(from:e.beginningOfDocument,to:next),s.range(of:"Short").location,"Down from the last cell line must reach the next row")
        let short=e.position(from:e.beginningOfDocument,offset:s.range(of:"Short").location)!
        let previous=e.position(from:short,in:.up,offset:1)!
        let previousOffset=e.offset(from:e.beginningOfDocument,to:previous)
        XCTAssertLessThan(previousOffset,s.range(of:"Second cell").location,"Up must return to the same column of the previous row")
        XCTAssertGreaterThanOrEqual(previousOffset,s.range(of:"column.").location-15)

    }

    func testFindDecorationUsesCellGeometry() {
        let e=editor(), s=sample as NSString
        let offset=s.range(of:"Second cell").location
        let start=e.position(from:e.beginningOfDocument,offset:offset)!
        let end=e.position(from:start,offset:11)!
        let range=e.textRange(from:start,to:end)!
        e.decorate(foundTextRange:range,document:nil,usingStyle:.highlighted)
        let rect=e.firstRect(for:range)
        XCTAssertGreaterThan(rect.minX,100,"Native Find must decorate the second cell")
        XCTAssertGreaterThan(rect.width,30)
        e.setContentOffset(CGPoint(x:0,y:200),animated:false)
        e.scrollRangeToVisible(NSRange(location:offset,length:11))
        XCTAssertGreaterThanOrEqual(rect.minY,e.contentOffset.y+e.adjustedContentInset.top)
        XCTAssertLessThanOrEqual(rect.maxY,e.contentOffset.y+e.bounds.height-e.adjustedContentInset.bottom)
        e.clearAllDecoratedFoundText()
        XCTAssertEqual(e.source,sample)
    }

    func testTypingKeepsCaretInViewportWhenCellGrows() {
        let e=editor(), s=sample as NSString
        let scene=UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let window=UIWindow(windowScene:scene), controller=UIViewController()
        controller.view=UIView(frame:window.bounds)
        controller.view.addSubview(e)
        window.rootViewController=controller
        window.makeKeyAndVisible()
        defer { e.resignFirstResponder();window.isHidden=true }
        e.becomeFirstResponder()
        e.selectedRange=NSRange(location:s.range(of:"column.").location,length:0)
        e.insertText(String(repeating:"words that make the row taller ",count:16))
        e.layoutIfNeeded()
        let rect=e.caretRect(for:e.selectedTextRange!.end)
        XCTAssertGreaterThanOrEqual(rect.minY,e.contentOffset.y+e.adjustedContentInset.top)
        XCTAssertLessThanOrEqual(rect.maxY,e.contentOffset.y+e.bounds.height-e.adjustedContentInset.bottom,"Typing must keep the actual drawn caret in view")
    }

}
