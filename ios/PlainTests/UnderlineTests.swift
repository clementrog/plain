import XCTest
import UIKit
@preconcurrency @testable import PlainKit
@testable import PlainPhone

@MainActor
final class UnderlineTests: XCTestCase {
    private func standard(_ view:UIView?=nil) {
        PlainPhoneEditor.use(PhoneFont.system[0]);PlainPhoneEditor.useText(size:nil,traits:view?.traitCollection ?? UITraitCollection(preferredContentSizeCategory:.large))
    }
    override func setUp() async throws { standard() }
    override func tearDown() async throws { standard() }

    /// The stray point at the right edge of a note: the underline of a link that starts a wrapped line.
    func testALinkThatStartsAWrappedLineIsUnderlinedAsAnyOther() throws {
        let window=UIWindow(frame:CGRect(x:0,y:0,width:402,height:700)),view=PlainPhoneEditor(frame:window.bounds)
        window.addSubview(view);window.makeKeyAndVisible();defer { window.isHidden=true }
        let link="[launch-notes.md](launch-notes.md)"
        for (font,size,bold) in [("sans",17,false),("sans",17,true),("sans",28,false),("sans",12,false),("serif",17,false),("mono",17,false),("Georgia",22,true)] as [(String,CGFloat,Bool)] {
            let it=bold ? "**\(link)**" : link,name="\(font) \(size) \(bold)"
            PlainPhoneEditor.use(PhoneFont(face:.init(rawValue:font)));PlainPhoneEditor.useText(size:size,traits:view.traitCollection)
            // As many words before it as leave no room for it on their line, one of them with hidden markers.
            var wraps=false
            for words in 4..<16 where !wraps {
                view.source="A **word** "+Array(repeating:"more",count:words).joined(separator:" ")+" \(it) end\n\n\(it) end"
                view.layoutIfNeeded();view.editorLayout.ensureLayout(for:view.textContainer)
                wraps=at(0,view).x < 1 && at(0,view).line > 0
            }
            XCTAssertTrue(wraps,name)
            RunLoop.main.run(until:Date()+0.05)
            let drawn=try lines(view),wrapped=try XCTUnwrap(drawn.first,name),usual=try XCTUnwrap(drawn.last,name)
            XCTAssertEqual(drawn.count,2,"\(name) \(drawn)")
            XCTAssertEqual(wrapped.x,usual.x,accuracy:1,name);XCTAssertEqual(wrapped.width,usual.width,accuracy:2,name);XCTAssertEqual(wrapped.rows,usual.rows,accuracy:1,name)
            let scale=Double(view.traitCollection.displayScale),apart=(at(1,view).line-at(0,view).line)*scale
            XCTAssertEqual(Double(usual.y-wrapped.y),apart,accuracy:2,name)
        }
    }
    /// Where the nth link's first letter is.
    private func at(_ n:Int,_ view:PlainPhoneEditor) -> (x:Double,line:Double) {
        let text=view.source as NSString,first=text.range(of:"[launch"),second=text.range(of:"[launch",range:NSRange(location:first.location+1,length:text.length-first.location-1))
        let glyph=view.editorLayout.glyphIndexForCharacter(at:(n == 0 ? first : second).location+1)
        let fragment=view.editorLayout.lineFragmentRect(forGlyphAt:glyph,effectiveRange:nil),place=view.editorLayout.location(forGlyphAt:glyph)
        return (fragment.minX+place.x,fragment.minY+place.y)
    }
    /// The long straight lines in the color of links, from top to bottom, in pixels.
    private func lines(_ view:PlainPhoneEditor) throws -> [(x:Int,y:Int,width:Int,rows:Int)] {
        let image=try XCTUnwrap(UIGraphicsImageRenderer(size:view.bounds.size).image { _ in view.drawHierarchy(in:view.bounds,afterScreenUpdates:true) }.cgImage),width=image.width,height=image.height
        var bytes=[UInt8](repeating:0,count:width*height*4)
        let context=try XCTUnwrap(CGContext(data:&bytes,width:width,height:height,bitsPerComponent:8,bytesPerRow:width*4,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image,in:CGRect(x:0,y:0,width:width,height:height))
        var found:[(x:Int,y:Int,width:Int,rows:Int)]=[]
        for y in 0..<height {
            var best=(x:0,width:0),start=0
            for x in 0...width {
                let i=(y*width+x)*4
                if x < width,bytes[i] < 120,bytes[i+2] > 200 { continue }
                if x-start > best.width { best=(start,x-start) };start=x+1
            }
            guard best.width > 120 else { continue }
            if let last=found.last,last.y+last.rows == y { found[found.count-1].rows += 1 } else { found.append((best.x,y,best.width,1)) }
        }
        return found
    }
}
