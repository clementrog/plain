import XCTest
import UIKit
@testable import PlainKit
@testable import PlainPhone

@MainActor
final class ThemeTests: XCTestCase {
    private let light=UITraitCollection(userInterfaceStyle:.light),dark=UITraitCollection(userInterfaceStyle:.dark)
    override func tearDown() async throws { Colors.shared.choose(.plain);Colors.shared.appearance = .automatic }
    private func hex(_ color:UIColor?,_ traits:UITraitCollection) -> String {
        var (r,g,b,a)=(CGFloat(0),CGFloat(0),CGFloat(0),CGFloat(0))
        color?.resolvedColor(with:traits).getRed(&r,green:&g,blue:&b,alpha:&a)
        return String(format:"#%02X%02X%02X",Int((r*255).rounded()),Int((g*255).rounded()),Int((b*255).rounded()))
    }
    /// How many points of what is on screen have this color.
    private func count(_ hex:String,in view:UIView) -> Int {
        let size=view.bounds.size,width=Int(size.width),height=Int(size.height)
        var bytes=[UInt8](repeating:0,count:width*height*4)
        bytes.withUnsafeMutableBytes { raw in
            let context=CGContext(data:raw.baseAddress,width:width,height:height,bitsPerComponent:8,bytesPerRow:width*4,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
            let image=UIGraphicsImageRenderer(size:size).image { _ in view.drawHierarchy(in:CGRect(origin:.zero,size:size),afterScreenUpdates:true) }
            context.draw(image.cgImage!,in:CGRect(x:0,y:0,width:width,height:height))
        }
        let wanted=stride(from:1,to:7,by:2).map { UInt8(hex.dropFirst($0).prefix(2),radix:16)! }
        return stride(from:0,to:bytes.count,by:4).filter { at in (0..<3).allSatisfy { abs(Int(bytes[at+$0])-Int(wanted[$0])) <= 2 } }.count
    }
    private func editor(_ text:String) -> (UIWindow,PlainPhoneEditor) {
        let window=UIWindow(frame:CGRect(x:0,y:0,width:390,height:700)),view=PlainPhoneEditor(frame:window.bounds)
        view.source=text;window.addSubview(view);window.makeKeyAndVisible();view.layoutIfNeeded()
        return (window,view)
    }

    func testTheAppHasEveryThemeOfTheMac() throws {
        XCTAssertEqual(PhoneTheme.all.map(\.name),["Plain","Graphite","Mineral","Catppuccin","Tokyo Night","Gruvbox","Rosé Pine"])
        for theme in PhoneTheme.all { XCTAssertEqual(PhoneTheme.named(theme.id),theme) }
        XCTAssertEqual(PhoneTheme.named("gone"),.plain);XCTAssertEqual(PhoneTheme.named("../Info"),.plain)
        XCTAssertNotNil(Bundle.main.url(forResource:"themes",withExtension:"txt"),"The licenses of the themes that are not Clément's")
    }
    func testPlainIsIOSsColorsAndAThemeHasItsOwnForEachRole() throws {
        let plain:[(String,UIColor,UIColor)]=[("text",Theme.text,.label),("label",Theme.label,.label),("secondary",Theme.secondary,.secondaryLabel),("dim",Theme.dim,.tertiaryLabel),("link",Theme.link,.link),
            ("boxFill",Theme.boxFill,.systemBlue),("tick",Theme.tick,.white),("line",Theme.line,.separator),("codeBackground",Theme.codeBackground,.quaternaryLabel),("box",Theme.box,.secondarySystemBackground)]
        for traits in [light,dark] { for (name,now,before) in plain { XCTAssertEqual(now.resolvedColor(with:traits),before.resolvedColor(with:traits),name) } }
        XCTAssertNil(Theme.tint)
        Colors.shared.choose(.named("tokyo-night"))
        let side=try XCTUnwrap(ThemeFile(Data(contentsOf:Bundle.main.bundleURL.appending(path:"themes/tokyo-night.plaintheme"))).light)
        for (name,now,color) in [("text",Theme.text,side.text),("label",Theme.label,side.text),("secondary",Theme.secondary,side.muted),("dim",Theme.dim,side.muted),("link",Theme.link,side.accent),("boxFill",Theme.boxFill,side.accent),("tick",Theme.tick,side.page),("page",Theme.page,side.page)] { XCTAssertEqual(hex(now,light),color.hex,name) }
    }
    func testAThemeColorsTheOpenNoteAndPlainGivesItsOwnBack() throws {
        let (window,view)=editor("# Title\n\nA [link](https://example.com).\n\n- [x] Done\n- [ ] Not yet\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n");defer { window.isHidden=true }
        view.overrideUserInterfaceStyle = .light;view.layoutIfNeeded()
        let before=(hex(view.backgroundColor,light),hex(view.backgroundColor,dark),hex(view.tintColor,light))
        XCTAssertEqual(before.0,"#FFFFFF");XCTAssertEqual(before.1,"#151D2D")
        XCTAssertEqual(count("#1A1B26",in:view),0)
        let theme=PhoneTheme.named("tokyo-night");Colors.shared.choose(theme)
        XCTAssertEqual(hex(view.backgroundColor,light),"#E1E2E7");XCTAssertEqual(hex(view.backgroundColor,dark),"#1A1B26")
        XCTAssertGreaterThan(count("#E1E2E7",in:view),200_000,"The page");XCTAssertGreaterThan(count("#2462B6",in:view),80,"The ticked box, the link")
        view.overrideUserInterfaceStyle = .dark
        XCTAssertGreaterThan(count("#1A1B26",in:view),200_000);XCTAssertGreaterThan(count("#7AA2F7",in:view),80)
        Colors.shared.choose(.plain)
        XCTAssertEqual(hex(view.backgroundColor,light),before.0);XCTAssertEqual(hex(view.backgroundColor,dark),before.1);XCTAssertEqual(hex(view.tintColor,light),before.2)
        XCTAssertGreaterThan(count("#151D2D",in:view),200_000)
    }
    func testAThemeOrLightAndDarkMoveNothingAndAreNoEdit() throws {
        let text=(1...120).map { "Paragraph \($0) with **bold** words and a [link](https://example.com).\n" }.joined(separator:"\n")
        let (window,view)=editor(text);defer { window.isHidden=true }
        view.selectedRange=NSRange(location:3000,length:12)
        view.replace(view.selectedTextRange!,withText:"typed words")
        view.selectedRange=NSRange(location:3100,length:20)
        view.setContentOffset(CGPoint(x:0,y:1500),animated:false);view.layoutIfNeeded()
        let source=view.source,offset=view.contentOffset,size=view.contentSize,canUndo=view.undoManager?.canUndo
        XCTAssertEqual(canUndo,true)
        for change in [{ Colors.shared.choose(.named("gruvbox")) },{ window.overrideUserInterfaceStyle = .dark },{ Colors.shared.choose(.named("mineral")) },{ window.overrideUserInterfaceStyle = .light },{ Colors.shared.choose(.plain) }] as [()->Void] {
            change();view.layoutIfNeeded();RunLoop.main.run(until:Date()+0.05)
            XCTAssertEqual(view.source,source);XCTAssertEqual(view.contentOffset,offset);XCTAssertEqual(view.contentSize,size)
            XCTAssertEqual(view.selectedRange,NSRange(location:3100,length:20))
        }
        view.undoManager?.undo()
        XCTAssertEqual(view.source,text,"One undo takes back the typing, and no color was one")
        view.undoManager?.redo();XCTAssertEqual(view.source,source)
    }
    func testAConflictHasTheColorsOfTheTheme() throws {
        let (window,view)=editor("One\n\nTwo\n");defer { window.isHidden=true }
        view.setConflicts([Conflict(id:0,range:NSRange(location:5,length:3),theirs:"Three")]) { _,_ in }
        func box() -> UIStackView? { view.subviews.compactMap { $0 as? UIStackView }.first }
        let plain=hex(box()?.backgroundColor,light);XCTAssertEqual(plain,hex(.secondarySystemBackground,light))
        Colors.shared.choose(.named("gruvbox"));XCTAssertNotEqual(hex(box()?.backgroundColor,light),plain)
        XCTAssertEqual(hex((box()?.arrangedSubviews.first as? UILabel)?.textColor,light),"#3C3836")
        Colors.shared.choose(.plain);XCTAssertEqual(hex(box()?.backgroundColor,light),plain)
    }
    func testTheRowOfKeysIsOneWithTheKeyboard() throws {
        let (window,view)=editor("One\n");defer { view.resignFirstResponder();window.isHidden=true }
        view.becomeFirstResponder()
        func key() -> UIView? { view.inputAccessoryView?.subviews.compactMap { $0 as? UIStackView }.first?.arrangedSubviews.first }
        XCTAssertEqual(hex(view.inputAccessoryView?.backgroundColor,light),"#E2E4E8");XCTAssertEqual(hex(key()?.backgroundColor,dark),"#3D4046")
        // What iOS's own keyboard is over the page of each, as measured on its pictures.
        for (id,traits,keys) in [("graphite",light,[225,226,229]),("graphite",dark,[28,28,29]),("catppuccin",light,[222,224,229]),("catppuccin",dark,[27,27,35]),("tokyo-night",light,[218,220,225]),("tokyo-night",dark,[26,27,32]),
                                 ("gruvbox",light,[228,224,207]),("gruvbox",dark,[29,29,30]),("rose-pine",light,[226,224,224]),("rose-pine",dark,[27,26,32])] {
            Colors.shared.choose(.named(id))
            let bar=hex(view.inputAccessoryView?.backgroundColor,traits)
            for (at,wanted) in zip([1,3,5],keys) { XCTAssertEqual(Double(Int(bar.dropFirst(at).prefix(2),radix:16)!),Double(wanted),accuracy:6,id+" "+bar) }
        }
        Colors.shared.choose(.plain);XCTAssertEqual(hex(view.inputAccessoryView?.backgroundColor,dark),"#171B23")
    }
    func testTheChoiceIsKept() {
        Colors.shared.choose(.named("rose-pine"));Colors.shared.appearance = .dark
        XCTAssertEqual(UserDefaults.standard.string(forKey:"Theme"),"rose-pine");XCTAssertEqual(UserDefaults.standard.string(forKey:"Appearance"),"dark")
        let window=UIWindow(frame:CGRect(x:0,y:0,width:10,height:10));window.makeKeyAndVisible();defer { window.isHidden=true }
        XCTAssertEqual(window.overrideUserInterfaceStyle,.dark,"A window that opens later too")
        Colors.shared.appearance = .automatic;XCTAssertEqual(UserDefaults.standard.string(forKey:"Appearance"),"automatic")
    }
}
