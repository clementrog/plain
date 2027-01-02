#if canImport(UIKit)
import UIKit
import CoreText

package typealias NSFont = UIFont
package typealias NSColor = UIColor
package typealias NSRect = CGRect
package typealias NSPoint = CGPoint
package typealias NSSize = CGSize
package typealias NSTextStorageEditActions = NSTextStorage.EditActions
package typealias NSGlyph = CGGlyph
package typealias NSBezierPath = UIBezierPath

extension UIFont {
    var isFixedPitch: Bool { fontDescriptor.symbolicTraits.contains(.traitMonoSpace) }
    func advancement(forGlyph glyph: CGGlyph) -> CGSize {
        var glyph = glyph, size = CGSize.zero
        CTFontGetAdvancesForGlyphs(self as CTFont, .horizontal, &glyph, &size, 1)
        return size
    }
}
extension UIColor {
    convenience init(_ color: ThemeFile.Color) { self.init(red:color.red,green:color.green,blue:color.blue,alpha:color.alpha) }
    var alphaComponent: CGFloat { cgColor.alpha }
    static var textColor: UIColor { .label }
    static var textBackgroundColor: UIColor { UIColor { $0.userInterfaceStyle == .dark ? UIColor(red:21/255,green:29/255,blue:45/255,alpha:1) : .white } }
    static var labelColor: UIColor { .label }
    static var secondaryLabelColor: UIColor { .secondaryLabel }
    static var tertiaryLabelColor: UIColor { .tertiaryLabel }
    static var quaternaryLabelColor: UIColor { .quaternaryLabel }
    static var separatorColor: UIColor { .separator }
    static var linkColor: UIColor { .link }
    static var controlAccentColor: UIColor { .systemBlue }
}
extension UIBezierPath {
    convenience init(roundedRect rect: CGRect, xRadius: CGFloat, yRadius: CGFloat) { self.init(roundedRect:rect,cornerRadius:min(xRadius,yRadius)) }
    func line(to point: CGPoint) { addLine(to:point) }
}
enum PlainComposite { case sourceOver }
extension CGRect {
    func fill(using: PlainComposite) { UIGraphicsGetCurrentContext()?.fill(self) }
    func fill() { UIGraphicsGetCurrentContext()?.fill(self) }
    func clip() { UIGraphicsGetCurrentContext()?.clip(to:self) }
}
struct NSGraphicsContext {
    let cgContext: CGContext
    static var current: Self? { UIGraphicsGetCurrentContext().map { Self(cgContext:$0) } }
    static func saveGraphicsState() { UIGraphicsGetCurrentContext()?.saveGState() }
    static func restoreGraphicsState() { UIGraphicsGetCurrentContext()?.restoreGState() }
}
#endif
