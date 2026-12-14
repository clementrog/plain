#if canImport(UIKit)
import UIKit
import CoreText
#else
import AppKit
#endif

/// An Excalidraw file, read and drawn natively: no web view, no network. The file is only read.
///
/// Shapes are drawn with the same hand-drawn strokes as Excalidraw: the arithmetic of rough.js and
/// the seed each element carries, so a shape wobbles the same way at every drawing.
package final class ExcalidrawDrawing {
    package struct Unreadable: Error, Equatable {
        package let reason: String
    }

    /// Past these the file is refused rather than drawn slowly.
    package static let maxBytes = 20_000_000
    static let maxElements = 10_000
    static let maxPoints = 50_000
    /// All the pictures in it together.
    static let maxPixels = 64_000_000
    /// The parts of every path and dash, and what a picture, a letter or a fade is worth: a small file
    /// can ask for endless drawing (a line of a million dots, a picture drawn thousands of times).
    static let maxWork = 300_000
    /// How many times the whole drawing may be painted over: shapes piled on one another each cost
    /// their area, however few they look.
    static let maxCover: CGFloat = 100

    /// What is drawn, in the drawing's own coordinates, with the room Excalidraw leaves around it.
    package private(set) var bounds = CGRect.null
    /// How many elements are drawn, by type.
    package private(set) var counts: [String: Int] = [:]
    /// What the writer of the file should know: what is not drawn, and text that does not fit its box.
    package private(set) var issues: [String] = []

    private var pieces: [Piece] = []
    private var background: Ink?
    var hasBackground: Bool { background != nil }
    /// The room around what is drawn.
    static let margin: CGFloat = 10

    // MARK: Reading

    package init(_ data: Data) throws {
        guard data.count <= Self.maxBytes else { throw Unreadable(reason: "is too large to draw") }
        guard let file = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw Unreadable(reason: "is not JSON")
        }
        guard let list = file["elements"] as? [[String: Any]] else { throw Unreadable(reason: "has no list of elements") }
        let elements = list.map(Element.init).filter { !$0.deleted }
        guard elements.count <= Self.maxElements, elements.reduce(0, { $0 + $1.text.utf16.count }) <= Self.maxWork,
              elements.reduce(0, { $0 + $1.points.count }) <= Self.maxPoints else { throw Unreadable(reason: "is too large to draw") }
        var pictures = Pictures(files: file["files"] as? [String: Any] ?? [:])
        // White is the page itself: the page of the window is the background, in light and in dark.
        if let color = (file["appState"] as? [String: Any])?["viewBackgroundColor"] as? String, let ink = Ink(color),
           ink.alpha > 0, ink != Ink(red: 1, green: 1, blue: 1, alpha: 1) {
            background = ink
        }
        var byID: [String: Element] = [:]
        for element in elements where !element.id.isEmpty {
            if byID[element.id] != nil { issues.append("two elements have the id \"\(element.id)\"") }
            byID[element.id] = element
        }
        // The label of an arrow interrupts its line.
        var labels: [String: CGRect] = [:]
        for element in elements where element.type == "text" {
            guard let container = element.containerID else { continue }
            guard let holder = byID[container] else {
                issues.append("text \"\(element.summary)\" is in \"\(container)\", which is not there")
                continue
            }
            if holder.isLinear { labels[container] = element.box.insetBy(dx: -4, dy: -2) } else { checkFit(element, in: holder) }
        }
        var work = 0
        for element in elements {
            if element.raw["label"] != nil {
                issues.append("\(element.type) \"\(element.id)\" has a \"label\", which is not part of the file format: write a text element with its containerId")
            }
            guard var piece = Piece(element, pictures: &pictures, issues: &issues) else { continue }
            if let label = labels[element.id] { piece.gap = label }
            if let frame = element.frameID.flatMap({ byID[$0] }), element.type != "frame" { piece.clip = frame.box }
            work += piece.work
            guard work <= Self.maxWork, pictures.pixels <= Self.maxPixels else { throw Unreadable(reason: "is too large to draw") }
            pieces.append(piece)
            counts[element.type, default: 0] += 1
            bounds = bounds.union(piece.bounds)
        }
        guard pictures.pixels <= Self.maxPixels else { throw Unreadable(reason: "is too large to draw") }
        guard !pieces.isEmpty, !bounds.isNull, !bounds.isInfinite else { throw Unreadable(reason: "is empty") }
        bounds = bounds.insetBy(dx: -Self.margin, dy: -Self.margin)
        let area = bounds.width * bounds.height
        guard area > 0, pieces.reduce(0, { $0 + $1.cover }) / area <= Self.maxCover else { throw Unreadable(reason: "is too large to draw") }
    }

    private func checkFit(_ text: Element, in holder: Element) {
        let size = Lettering(text).size
        // The room a shape leaves for its text: Excalidraw keeps 5 points clear, and less of an ellipse or a diamond.
        let share: CGFloat = holder.type == "ellipse" ? 0.7071 : holder.type == "diamond" ? 0.5 : 1
        let room = CGSize(width: holder.box.width * share - 10, height: holder.box.height * share - 10)
        if size.width > room.width + 1 || size.height > room.height + 1 {
            issues.append("text \"\(text.summary)\" needs \(Int(size.width.rounded(.up)))x\(Int(size.height.rounded(.up))) and \"\(holder.id)\" leaves it \(Int(room.width))x\(Int(room.height))")
        }
    }

    // MARK: Drawing

    /// Draws the whole drawing into `rect`, in a context whose y grows downwards, as a text view's.
    package func draw(in rect: CGRect, context: CGContext, dark: Bool) {
        guard bounds.width > 0, bounds.height > 0, rect.width > 0, rect.height > 0 else { return }
        context.saveGState()
        defer { context.restoreGState() }
        if let background {
            context.setFillColor(background.color(dark: dark))
            // The system stops the program on a corner larger than half the side.
            context.addPath(CGPath(roundedRect: rect, cornerWidth: min(6, rect.width / 2), cornerHeight: min(6, rect.height / 2), transform: nil))
            context.fillPath()
        }
        context.clip(to: rect)
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / bounds.width, y: rect.height / bounds.height)
        context.translateBy(x: -bounds.minX, y: -bounds.minY)
        let visible = context.boundingBoxOfClipPath
        for piece in pieces where piece.bounds.intersects(visible) { piece.draw(in: context, dark: dark) }
    }

    /// A picture of the drawing, at most `maxSide` pixels on a side.
    package func image(dark: Bool, scale: CGFloat = 2, maxSide: CGFloat = 4000) -> CGImage? {
        let scale = min(scale, maxSide / max(bounds.width, bounds.height))
        let width = Int((bounds.width * scale).rounded(.up)), height = Int((bounds.height * scale).rounded(.up))
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let page: CGFloat = dark ? 0.07 : 1
        context.setFillColor(CGColor(srgbRed: page, green: page, blue: page, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        draw(in: CGRect(x: 0, y: 0, width: width, height: height), context: context, dark: dark)
        return context.makeImage()
    }
}

// MARK: - One element of the file

/// The fields of an element, each with the value Excalidraw gives it when it is left out.
private struct Element {
    let raw: [String: Any]
    let type: String
    let id: String
    /// Where it is, before its rotation.
    let box: CGRect
    let angle: CGFloat
    let points: [CGPoint]

    init(_ raw: [String: Any]) {
        self.raw = raw
        type = raw["type"] as? String ?? ""
        id = raw["id"] as? String ?? ""
        angle = Self.number(raw["angle"]) ?? 0
        let x = Self.number(raw["x"]) ?? 0, y = Self.number(raw["y"]) ?? 0
        points = (raw["points"] as? [[Any]] ?? []).compactMap { pair in
            guard pair.count >= 2, let px = Self.number(pair[0]), let py = Self.number(pair[1]) else { return nil }
            return CGPoint(x: x + px, y: y + py)
        }
        if points.count > 1, ["line", "arrow", "freedraw"].contains(type) {
            let xs = points.map(\.x), ys = points.map(\.y)
            box = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        } else {
            box = CGRect(x: x, y: y, width: Self.number(raw["width"]) ?? 0, height: Self.number(raw["height"]) ?? 0).standardized
        }
    }

    /// A number a drawing can hold: a file cannot ask for a size that overflows.
    static func number(_ value: Any?) -> CGFloat? {
        guard let number = value as? NSNumber else { return nil }
        let double = number.doubleValue
        guard double.isFinite, abs(double) <= 100_000 else { return nil }
        return CGFloat(double)
    }

    var deleted: Bool { raw["isDeleted"] as? Bool ?? false }
    var isLinear: Bool { type == "line" || type == "arrow" }
    var containerID: String? { raw["containerId"] as? String }
    var frameID: String? { raw["frameId"] as? String }
    var stroke: Ink? { Ink(raw["strokeColor"] as? String ?? "#1e1e1e").flatMap { $0.alpha > 0 ? $0 : nil } }
    var fill: Ink? { (raw["backgroundColor"] as? String).flatMap(Ink.init).flatMap { $0.alpha > 0 ? $0 : nil } }
    var fillStyle: String { raw["fillStyle"] as? String ?? "solid" }
    var strokeStyle: String { raw["strokeStyle"] as? String ?? "solid" }
    var strokeWidth: CGFloat { min(max(Self.number(raw["strokeWidth"]) ?? 2, 0.1), 100) }
    var roughness: CGFloat { min(max(Self.number(raw["roughness"]) ?? 1, 0), 5) }
    var opacity: CGFloat { min(max((Self.number(raw["opacity"]) ?? 100) / 100, 0), 1) }
    var isRound: Bool { raw["roundness"] is [String: Any] || raw["strokeSharpness"] as? String == "round" }
    var isElbow: Bool { raw["elbowed"] as? Bool ?? false }
    /// Without a seed of its own (a file written by hand), one that stays the same.
    var seed: Int32 {
        if let seed = raw["seed"] as? NSNumber, seed.int32Value != 0 { return seed.int32Value }
        return id.utf8.reduce(Int32(7)) { $0 &* 31 &+ Int32($1) } | 1
    }
    var text: String { raw["text"] as? String ?? "" }
    var summary: String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return line.count > 40 ? line.prefix(40) + "…" : line
    }

    func cornerRadius(_ side: CGFloat) -> CGFloat {
        guard isRound else { return 0 }
        let roundness = raw["roundness"] as? [String: Any]
        guard Self.number(roundness?["type"]) == 3 else { return side * 0.25 }
        let fixed = max(Self.number(roundness?["value"]) ?? 32, 0)
        return side <= fixed / 0.25 ? side * 0.25 : fixed
    }
}

// MARK: - Colours

private struct Ink: Equatable {
    var red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat

    init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
        (self.red, self.green, self.blue, self.alpha) = (red, green, blue, alpha)
    }

    private static let named: [String: String] = [
        "black": "#000000", "white": "#ffffff", "red": "#ff0000", "green": "#008000", "blue": "#0000ff",
        "gray": "#808080", "grey": "#808080", "orange": "#ffa500", "yellow": "#ffff00", "purple": "#800080"]

    init?(_ css: String) {
        let name = css.trimmingCharacters(in: .whitespaces).lowercased()
        if name == "transparent" { self.init(red: 0, green: 0, blue: 0, alpha: 0); return }
        var hex = Self.named[name] ?? name
        guard hex.hasPrefix("#") else { return nil }
        hex.removeFirst()
        if hex.count == 3 || hex.count == 4 { hex = hex.map { "\($0)\($0)" }.joined() }
        if hex.count == 6 { hex += "ff" }
        guard hex.count == 8, let value = UInt32(hex, radix: 16) else { return nil }
        self.init(red: CGFloat(value >> 24 & 0xff) / 255, green: CGFloat(value >> 16 & 0xff) / 255,
                  blue: CGFloat(value >> 8 & 0xff) / 255, alpha: CGFloat(value & 0xff) / 255)
    }

    /// In dark, what Excalidraw's dark theme shows: its filter, `invert(93%) hue-rotate(180deg)`.
    func color(dark: Bool) -> CGColor {
        guard dark else { return CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }
        let r = 0.93 - 0.86 * red, g = 0.93 - 0.86 * green, b = 0.93 - 0.86 * blue
        func unit(_ value: CGFloat) -> CGFloat { min(max(value, 0), 1) }
        return CGColor(srgbRed: unit(-0.574 * r + 1.43 * g + 0.144 * b), green: unit(0.426 * r + 0.43 * g + 0.144 * b),
                       blue: unit(0.426 * r + 1.43 * g - 0.856 * b), alpha: alpha)
    }
}

// MARK: - Hand-drawn lines

/// The strokes of rough.js, which Excalidraw draws with.
private struct Rough {
    private var seed: Int32
    var roughness: CGFloat
    /// A dashed or dotted line is drawn once, not twice.
    let single: Bool
    private var keepsEnds: Bool { roughness < 2 }
    private let reach: CGFloat = 2

    init(_ element: Element) {
        seed = element.seed
        single = element.strokeStyle != "solid"
        // A small shape wobbles less.
        let longest = max(element.box.width, element.box.height), shortest = min(element.box.width, element.box.height)
        let own = element.roughness
        let keeps = (shortest >= 20 && longest >= 50) || (shortest >= 15 && element.isRound && !element.isLinear)
            || (element.isLinear && longest >= 50)
        roughness = keeps ? own : min(own / (longest < 10 ? 3 : 2), 2.5)
    }

    private mutating func random() -> CGFloat {
        seed = 48271 &* seed
        return CGFloat(seed & 0x7fffffff) / 2147483648
    }

    private mutating func offset(_ low: CGFloat, _ high: CGFloat, _ gain: CGFloat = 1) -> CGFloat {
        roughness * gain * (random() * (high - low) + low)
    }

    private mutating func offset(_ reach: CGFloat, _ gain: CGFloat = 1) -> CGFloat { offset(-reach, reach, gain) }

    private mutating func stroke(_ a: CGPoint, _ b: CGPoint, overlay: Bool, into path: CGMutablePath) {
        let length = hypot(b.x - a.x, b.y - a.y)
        let gain: CGFloat = length < 200 ? 1 : length > 500 ? 0.4 : -0.0016668 * length + 1.233334
        let full = reach * 10 > length ? length / 10 : reach
        let spread = overlay ? full / 2 : full
        let diverge = 0.2 + random() * 0.2
        let bendX = offset(reach * (b.y - a.y) / 200, gain), bendY = offset(reach * (a.x - b.x) / 200, gain)
        let keeps = keepsEnds
        path.move(to: CGPoint(x: a.x + (keeps ? 0 : offset(spread, gain)), y: a.y + (keeps ? 0 : offset(spread, gain))))
        let c1 = CGPoint(x: bendX + a.x + (b.x - a.x) * diverge + offset(spread, gain), y: bendY + a.y + (b.y - a.y) * diverge + offset(spread, gain))
        let c2 = CGPoint(x: bendX + a.x + 2 * (b.x - a.x) * diverge + offset(spread, gain),
                         y: bendY + a.y + 2 * (b.y - a.y) * diverge + offset(spread, gain))
        path.addCurve(to: CGPoint(x: b.x + (keeps ? 0 : offset(spread, gain)), y: b.y + (keeps ? 0 : offset(spread, gain))), control1: c1, control2: c2)
    }

    mutating func line(_ a: CGPoint, _ b: CGPoint, into path: CGMutablePath) {
        guard roughness > 0 else {
            path.move(to: a)
            path.addLine(to: b)
            return
        }
        stroke(a, b, overlay: false, into: path)
        if !single { stroke(a, b, overlay: true, into: path) }
    }

    /// Each part of an outline made of lines and curves.
    mutating func outline(_ shape: CGPath, into path: CGMutablePath) {
        guard roughness > 0 else { return path.addPath(shape) }
        var parts: [(CGPathElementType, [CGPoint])] = []
        shape.applyWithBlock { element in
            let count = [CGPathElementType.moveToPoint: 1, .addLineToPoint: 1, .addQuadCurveToPoint: 2, .addCurveToPoint: 3][element.pointee.type] ?? 0
            parts.append((element.pointee.type, (0..<count).map { element.pointee.points[$0] }))
        }
        var current = CGPoint.zero, start = CGPoint.zero
        for (kind, points) in parts {
            switch kind {
            case .moveToPoint:
                current = points[0]
                start = current
            case .addLineToPoint:
                line(current, points[0], into: path)
                current = points[0]
            case .addQuadCurveToPoint:
                let c = points[0], end = points[1]
                curve(current, CGPoint(x: current.x + (c.x - current.x) * 2 / 3, y: current.y + (c.y - current.y) * 2 / 3),
                      CGPoint(x: end.x + (c.x - end.x) * 2 / 3, y: end.y + (c.y - end.y) * 2 / 3), end, into: path)
                current = end
            case .addCurveToPoint:
                curve(current, points[0], points[1], points[2], into: path)
                current = points[2]
            case .closeSubpath:
                if current != start { line(current, start, into: path) }
                current = start
            @unknown default: break
            }
        }
    }

    private mutating func curve(_ a: CGPoint, _ c1: CGPoint, _ c2: CGPoint, _ b: CGPoint, into path: CGMutablePath) {
        for pass in 0..<(single ? 1 : 2) {
            let spread = pass == 0 ? reach : reach + 0.3
            let keeps = keepsEnds
            path.move(to: pass == 0 || keeps ? a : CGPoint(x: a.x + offset(reach), y: a.y + offset(reach)))
            let end = keeps ? b : CGPoint(x: b.x + offset(spread), y: b.y + offset(spread))
            path.addCurve(to: end, control1: CGPoint(x: c1.x + offset(spread), y: c1.y + offset(spread)),
                          control2: CGPoint(x: c2.x + offset(spread), y: c2.y + offset(spread)))
        }
    }

    /// A smooth line through points.
    mutating func curve(through points: [CGPoint], into path: CGMutablePath) {
        guard points.count > 2 else {
            if points.count == 2 { line(points[0], points[1], into: path) }
            return
        }
        guard roughness > 0 else { return Self.smooth([points[0]] + points + [points[points.count - 1]], into: path) }
        for pass in 0..<(single ? 1 : 2) {
            let spread = pass == 0 ? 1 + roughness * 0.2 : 1.5 * (1 + roughness * 0.22)
            var moved: [CGPoint] = []
            for (index, point) in points.enumerated() {
                // The ends stay where they are, so an arrow meets its head and its box.
                let isEnd = index == 0 || index == points.count - 1
                moved.append(isEnd && keepsEnds ? point : CGPoint(x: point.x + offset(spread), y: point.y + offset(spread)))
            }
            Self.smooth([moved[0]] + moved + [moved[moved.count - 1]], into: path)
        }
    }

    mutating func ellipse(in box: CGRect, into path: CGMutablePath) {
        guard roughness > 0 else { return path.addEllipse(in: box) }
        let rx = box.width / 2, ry = box.height / 2, cx = box.midX, cy = box.midY
        let around = sqrt(2 * CGFloat.pi * sqrt((rx * rx + ry * ry) / 2))
        let step = 2 * CGFloat.pi / ceil(max(9, 9 / sqrt(200) * around))
        for pass in 0..<(single ? 1 : 2) {
            let spread: CGFloat = pass == 0 ? 1 : 1.5
            let inner = pass == 0 ? offset(0.4, 1) : 0
            let overlap = pass == 0 ? step * offset(0.1, inner) : 0
            let start = offset(0.5) - CGFloat.pi / 2
            var points: [CGPoint] = []
            func at(_ angle: CGFloat, _ share: CGFloat, _ rough: inout Rough) -> CGPoint {
                CGPoint(x: rough.offset(spread) + cx + share * rx * cos(angle), y: rough.offset(spread) + cy + share * ry * sin(angle))
            }
            points.append(at(start - step, 0.9, &self))
            var angle = start
            while angle < 2 * CGFloat.pi + start - 0.01 {
                points.append(at(angle, 1, &self))
                angle += step
            }
            points.append(at(start + 2 * CGFloat.pi + overlap * 0.5, 1, &self))
            points.append(at(start + overlap, 0.98, &self))
            points.append(at(start + overlap * 0.5, 0.9, &self))
            Self.smooth(points, into: path)
        }
    }

    /// Curves from the second point to the last but one, the ones at the ends giving the direction.
    static func smooth(_ points: [CGPoint], into path: CGMutablePath) {
        guard points.count > 3 else { return }
        path.move(to: points[1])
        for index in 1..<(points.count - 2) {
            let (a, b, c, d) = (points[index - 1], points[index], points[index + 1], points[index + 2])
            path.addCurve(to: c, control1: CGPoint(x: b.x + (c.x - a.x) / 6, y: b.y + (c.y - a.y) / 6),
                          control2: CGPoint(x: c.x + (b.x - d.x) / 6, y: c.y + (b.y - d.y) / 6))
        }
    }

    /// The lines of a hatched fill, across a box. The shape clips them.
    /// A few lines to a path: the system's drawing of one path slows with the square of its crossings.
    mutating func hatch(_ box: CGRect, gap: CGFloat, degrees: CGFloat) -> [CGPath] {
        let reach = hypot(box.width, box.height) / 2
        // A huge shape is hatched wider rather than with lines without end.
        let gap = max(gap, reach / 400, 0.5)
        let angle = degrees * CGFloat.pi / 180
        let along = CGPoint(x: cos(angle), y: sin(angle)), across = CGPoint(x: -sin(angle), y: cos(angle))
        var paths: [CGMutablePath] = []
        var at = -reach, count = 0
        while at <= reach {
            if count % 8 == 0 { paths.append(CGMutablePath()) }
            count += 1
            let middle = CGPoint(x: box.midX + across.x * at, y: box.midY + across.y * at)
            line(CGPoint(x: middle.x - along.x * reach, y: middle.y - along.y * reach),
                 CGPoint(x: middle.x + along.x * reach, y: middle.y + along.y * reach), into: paths[paths.count - 1])
            at += gap
        }
        return paths
    }
}

// MARK: - Text

private struct Lettering {
    let lines: [CTLine]
    let widths: [CGFloat]
    let font: CTFont
    let lineHeight: CGFloat

    var size: CGSize { CGSize(width: widths.max() ?? 0, height: lineHeight * CGFloat(lines.count)) }

    init(_ element: Element) {
        let size = min(max(Element.number(element.raw["fontSize"]) ?? 20, 1), 2000)
        let family = Int(Element.number(element.raw["fontFamily"]) ?? 5)
        self.init(text: element.text, size: size, family: family,
                  lineHeight: min(max(Element.number(element.raw["lineHeight"]) ?? 1.25, 0.5), 5))
    }

    init(text: String, size: CGFloat, family: Int, lineHeight: CGFloat) {
        let font = Self.font(family: family, size: size)
        self.font = font
        self.lineHeight = size * lineHeight
        // The colour is the context's at drawing time: the same lines serve light and dark.
        let attributes: [NSAttributedString.Key: Any] = [
            .init(kCTFontAttributeName as String): font, .init(kCTForegroundColorFromContextAttributeName as String): true]
        lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map {
            CTLineCreateWithAttributedString(NSAttributedString(string: String($0), attributes: attributes))
        }
        widths = lines.map { CGFloat(CTLineGetTypographicBounds($0, nil, nil, nil)) }
    }

    /// The area its letters paint: their box, or more when they are drawn over one another.
    func ink(in box: CGFloat) -> CGFloat {
        let size = CTFontGetSize(font)
        return max(box, CGFloat(lines.reduce(0) { $0 + CTLineGetGlyphCount($1) }) * size * size / 2)
    }

    /// Excalidraw's own font when it is installed, else the hand-drawn font every Mac and iPhone has.
    private static func font(family: Int, size: CGFloat) -> CTFont {
        let names: [String]
        switch family {
        case 1, 4, 5: names = ["Excalifont", "Excalifont-Regular", "Virgil", "ChalkboardSE-Regular"]
        case 3: names = ["CascadiaCode-Regular", "Cascadia Code", "Menlo-Regular"]
        case 8: names = ["ComicShannsMono-Regular", "Menlo-Regular"]
        case 6: names = ["Nunito-Regular", "Nunito", "HelveticaNeue"]
        case 7: names = ["LilitaOne", "Lilita One", "HelveticaNeue-CondensedBlack"]
        default: names = ["Helvetica"]
        }
        for name in names { if let font = NSFont(name: name, size: size) { return font as CTFont } }
        return NSFont.systemFont(ofSize: size) as CTFont
    }

    /// Draws the lines in a box. A font wider than the one the file was measured with is made
    /// smaller, to a fifth less, so a word stays in its box.
    func draw(in box: CGRect, align: String, vertical: String, context: CGContext) {
        let natural = size
        let shrink = box.width > 1 && natural.width > box.width ? max(box.width / natural.width, 0.8) : 1
        let ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font)
        context.saveGState()
        defer { context.restoreGState() }
        context.textMatrix = .identity
        let slack = box.height > 1 ? box.height - natural.height : 0
        let top = vertical == "middle" ? slack / 2 : vertical == "bottom" ? slack : 0
        for (index, line) in lines.enumerated() {
            let width = widths[index] * shrink
            let x = align == "center" ? box.midX - width / 2 : align == "right" ? box.maxX - width : box.minX
            let baseline = box.minY + top + CGFloat(index) * lineHeight + (lineHeight - ascent - descent) / 2 + ascent
            context.saveGState()
            context.translateBy(x: x, y: baseline)
            context.scaleBy(x: shrink, y: -shrink)
            context.textPosition = .zero
            CTLineDraw(line, context)
            context.restoreGState()
        }
    }
}

// MARK: - Pictures

/// The pictures of a file, each decoded once however often it is drawn.
private struct Pictures {
    let files: [String: Any]
    private var decoded: [String: CGImage?] = [:]
    /// Of all those asked for, as their headers say, before any is decoded.
    private(set) var pixels = 0

    init(files: [String: Any]) { self.files = files }

    mutating func picture(_ id: String) -> CGImage? {
        if let known = decoded[id] { return known }
        // Past the limit the file is refused: nothing more is decoded.
        guard pixels <= ExcalidrawDrawing.maxPixels else { return nil }
        let picture = decode(id)
        decoded[id] = .some(picture)
        return picture
    }

    private mutating func decode(_ id: String) -> CGImage? {
        guard let file = files[id] as? [String: Any],
              let url = file["dataURL"] as? String, url.hasPrefix("data:image/"), let comma = url.firstIndex(of: ","),
              url[..<comma].hasSuffix(";base64"),
              let data = Data(base64Encoded: String(url[url.index(after: comma)...]), options: .ignoreUnknownCharacters),
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        // A small file can unpack to a huge picture: its size is counted first.
        guard let header = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (header[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (header[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, width > 0, height > 0 else { return nil }
        let (size, tooLarge) = width.multipliedReportingOverflow(by: height)
        pixels = tooLarge || size > ExcalidrawDrawing.maxPixels ? ExcalidrawDrawing.maxPixels + 1 : pixels + size
        guard pixels <= ExcalidrawDrawing.maxPixels else { return nil }
        // At most 4096 pixels on a side once decoded.
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 4096]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

// MARK: - What is drawn for an element

private struct Piece {
    private struct Layer {
        enum Paint { case fill, stroke(width: CGFloat, dash: [CGFloat]) }
        /// One, or the parts of a very long line.
        let paths: [CGPath]
        let ink: Ink
        let paint: Paint
        let clip: CGPath?

        init(paths: [CGPath], ink: Ink, paint: Paint, clip: CGPath? = nil) {
            (self.paths, self.ink, self.paint, self.clip) = (paths, ink, paint, clip)
        }

        init(path: CGPath, ink: Ink, paint: Paint) {
            if case .stroke = paint {
                self.init(paths: Self.parts(path), ink: ink, paint: paint)
            } else {
                self.init(paths: [path], ink: ink, paint: paint)
            }
        }

        /// The system's drawing of one path slows with the square of its crossings: a line of thousands
        /// of points is drawn in parts, joined by their round ends.
        private static func parts(_ path: CGPath) -> [CGPath] {
            var parts = [CGMutablePath()], count = 0
            var current = CGPoint.zero, start = CGPoint.zero
            path.applyWithBlock { element in
                let points = element.pointee.points
                if count >= 64 {
                    parts.append(CGMutablePath())
                    if element.pointee.type != .moveToPoint { parts[parts.count - 1].move(to: current) }
                    count = 0
                }
                let part = parts[parts.count - 1]
                count += 1
                switch element.pointee.type {
                case .moveToPoint:
                    part.move(to: points[0])
                    current = points[0]
                    start = current
                case .addLineToPoint:
                    part.addLine(to: points[0])
                    current = points[0]
                case .addQuadCurveToPoint:
                    part.addQuadCurve(to: points[1], control: points[0])
                    current = points[1]
                case .addCurveToPoint:
                    part.addCurve(to: points[2], control1: points[0], control2: points[1])
                    current = points[2]
                case .closeSubpath:
                    part.addLine(to: start)
                    current = start
                @unknown default: break
                }
            }
            return parts.count > 1 ? parts : [path]
        }
    }

    private var layers: [Layer] = []
    private var lettering: (lines: Lettering, box: CGRect, align: String, vertical: String, ink: Ink)?
    private var image: (image: CGImage, box: CGRect, flip: CGSize)?
    private let opacity: CGFloat
    private let angle: CGFloat
    private let center: CGPoint
    /// With its rotation, and the width of its lines.
    private(set) var bounds: CGRect
    /// The same before its rotation.
    private var level = CGRect.zero
    /// Where the label of an arrow interrupts it.
    var gap: CGRect?
    /// The frame it is in.
    var clip: CGRect?

    /// The area it paints, a picture and a fade counted as more. See `ExcalidrawDrawing.maxCover`.
    var cover: CGFloat {
        let area = bounds.width * bounds.height
        var total = (image == nil ? 0 : 4 * area) + (lettering?.lines.ink(in: area) ?? 0) + (opacity < 1 ? 2 * area : 0)
        for layer in layers {
            switch layer.paint {
            case .fill: total += area
            case .stroke(let width, let dash):
                // With the round ends of each line, or of each dash.
                for path in layer.paths {
                    let length = Self.length(path)
                    var ends: CGFloat = dash.isEmpty ? 0 : length / dash.reduce(0, +)
                    path.applyWithBlock { if $0.pointee.type == .moveToPoint { ends += 1 } }
                    total += (length + ends * width) * width
                }
            }
        }
        return total
    }

    private static func length(_ path: CGPath) -> CGFloat {
        var length: CGFloat = 0, current = CGPoint.zero, start = CGPoint.zero
        path.applyWithBlock { element in
            let count = [CGPathElementType.moveToPoint: 1, .addLineToPoint: 1, .addQuadCurveToPoint: 2, .addCurveToPoint: 3][element.pointee.type] ?? 0
            let end = count == 0 ? start : element.pointee.points[count - 1]
            if element.pointee.type == .moveToPoint { start = end } else { length += hypot(end.x - current.x, end.y - current.y) }
            current = end
        }
        return length
    }

    /// How much there is to draw. See `ExcalidrawDrawing.maxWork`.
    var work: Int {
        var total = 1 + (opacity < 1 ? 100 : 0) + (lettering?.lines.lines.reduce(0) { $0 + 4 + CTLineGetGlyphCount($1) } ?? 0)
            + (image.map { $0.image.width * $0.image.height / 2000 } ?? 0)
        for layer in layers {
            // A fill and a clip cost the square of their parts, which may all cross.
            func parts(_ path: CGPath) -> Int {
                var count = 0
                path.applyWithBlock { _ in count += 1 }
                return count
            }
            func filled(_ path: CGPath) -> Int { parts(path) * parts(path) / 4 + 1 }
            total += layer.clip.map(filled) ?? 0
            for path in layer.paths {
                if case .fill = layer.paint { total += filled(path) } else { total += parts(path) }
                if case .stroke(_, let dash) = layer.paint, !dash.isEmpty { total += Int(Self.length(path) / dash.reduce(0, +)) }
            }
        }
        return total
    }

    /// Nil for an element that draws nothing.
    init?(_ element: Element, pictures: inout Pictures, issues: inout [String]) {
        opacity = element.opacity
        angle = element.angle
        center = CGPoint(x: element.box.midX, y: element.box.midY)
        bounds = element.box
        var rough = Rough(element)
        let box = element.box
        switch element.type {
        case "rectangle", "embeddable", "iframe":
            let radius = element.cornerRadius(min(box.width, box.height))
            shape(Self.rectangle(box, radius: radius), element, &rough)
        case "diamond":
            shape(Self.diamond(box, element), element, &rough)
        case "ellipse":
            fill(CGPath(ellipseIn: box, transform: nil), element, &rough)
            let path = CGMutablePath()
            rough.ellipse(in: box, into: path)
            stroke(path, element)
        case "line", "arrow":
            guard element.points.count > 1 else {
                issues.append("\(element.type) \"\(element.id)\" has fewer than two points and is not drawn")
                return nil
            }
            linear(element, &rough)
        case "freedraw":
            guard !element.points.isEmpty else { return nil }
            let path = CGMutablePath()
            let points = element.points
            if points.count > 2 { Rough.smooth([points[0]] + points + [points[points.count - 1]], into: path) } else {
                path.move(to: points[0])
                path.addLine(to: points[points.count - 1])
            }
            if points.count > 2, Self.closes(points) { fill(Self.filled(path, points), element, &rough) }
            // Excalidraw's pen: about two and a half times the width of a line, round.
            if let ink = element.stroke {
                layers.append(Layer(path: path, ink: ink, paint: .stroke(width: element.strokeWidth * 2.5, dash: [])))
            }
            bounds = bounds.insetBy(dx: -element.strokeWidth * 1.5, dy: -element.strokeWidth * 1.5)
        case "text":
            guard let ink = element.stroke, !element.text.isEmpty else { return nil }
            let lines = Lettering(element)
            let align = element.raw["textAlign"] as? String ?? "left"
            lettering = (lines, box, align, element.raw["verticalAlign"] as? String ?? "top", ink)
            // A file written by hand may give no size, or one too small: what is drawn counts.
            var drawn = box
            drawn.size = CGSize(width: max(box.width, lines.size.width), height: max(box.height, lines.size.height))
            if align == "center" { drawn.origin.x = box.midX - drawn.width / 2 }
            if align == "right" { drawn.origin.x = box.maxX - drawn.width }
            if lines.size.height > box.height, box.height > 1, element.raw["verticalAlign"] as? String == "middle" {
                drawn.origin.y = box.midY - drawn.height / 2
            }
            bounds = drawn
        case "image":
            guard let decoded = Self.image(element, &pictures) else {
                issues.append("image \"\(element.id)\" has no picture Plain can draw")
                return nil
            }
            let scale = (element.raw["scale"] as? [Any] ?? []).map { Element.number($0) ?? 1 }
            image = (decoded, box, CGSize(width: (scale.first ?? 1) < 0 ? -1 : 1, height: scale.count > 1 && scale[1] < 0 ? -1 : 1))
        case "frame", "magicframe":
            let ink = Ink(red: 0.733, green: 0.733, blue: 0.733, alpha: 1)
            layers.append(Layer(path: CGPath(roundedRect: box, cornerWidth: min(8, box.width / 2), cornerHeight: min(8, box.height / 2), transform: nil),
                                ink: ink, paint: .stroke(width: 2, dash: [])))
            let name = String(String.UnicodeScalarView((element.raw["name"] as? String ?? "Frame").unicodeScalars.prefix(200)))
            let lines = Lettering(text: name, size: 14, family: 2, lineHeight: 1.25)
            let place = CGRect(x: box.minX, y: box.minY - lines.lineHeight - 4, width: max(box.width, lines.size.width), height: lines.lineHeight)
            lettering = (lines, place, "left", "top", Ink(red: 0.6, green: 0.6, blue: 0.6, alpha: 1))
            bounds = bounds.union(place)
        case "selection":
            return nil
        default:
            issues.append("element \"\(element.id)\" of type \"\(element.type)\" is not drawn")
            return nil
        }
        guard !bounds.isNull, !bounds.isInfinite else { return nil }
        level = bounds
        if angle != 0 {
            let turn = CGAffineTransform(translationX: center.x, y: center.y).rotated(by: angle).translatedBy(x: -center.x, y: -center.y)
            bounds = bounds.applying(turn)
        }
    }

    // MARK: Shapes

    private static func rectangle(_ box: CGRect, radius: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let r = min(radius, box.width / 2, box.height / 2)
        guard r > 0 else {
            path.addLines(between: [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY),
                                    CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY)])
            path.closeSubpath()
            return path
        }
        path.move(to: CGPoint(x: box.minX + r, y: box.minY))
        path.addLine(to: CGPoint(x: box.maxX - r, y: box.minY))
        path.addQuadCurve(to: CGPoint(x: box.maxX, y: box.minY + r), control: CGPoint(x: box.maxX, y: box.minY))
        path.addLine(to: CGPoint(x: box.maxX, y: box.maxY - r))
        path.addQuadCurve(to: CGPoint(x: box.maxX - r, y: box.maxY), control: CGPoint(x: box.maxX, y: box.maxY))
        path.addLine(to: CGPoint(x: box.minX + r, y: box.maxY))
        path.addQuadCurve(to: CGPoint(x: box.minX, y: box.maxY - r), control: CGPoint(x: box.minX, y: box.maxY))
        path.addLine(to: CGPoint(x: box.minX, y: box.minY + r))
        path.addQuadCurve(to: CGPoint(x: box.minX + r, y: box.minY), control: CGPoint(x: box.minX, y: box.minY))
        path.closeSubpath()
        return path
    }

    private static func diamond(_ box: CGRect, _ element: Element) -> CGPath {
        let path = CGMutablePath()
        let top = CGPoint(x: box.midX, y: box.minY), right = CGPoint(x: box.maxX, y: box.midY)
        let bottom = CGPoint(x: box.midX, y: box.maxY), left = CGPoint(x: box.minX, y: box.midY)
        guard element.isRound else {
            path.addLines(between: [top, right, bottom, left])
            path.closeSubpath()
            return path
        }
        let v = element.cornerRadius(box.width / 2), h = element.cornerRadius(box.height / 2)
        path.move(to: CGPoint(x: top.x + v, y: top.y + h))
        path.addLine(to: CGPoint(x: right.x - v, y: right.y - h))
        path.addCurve(to: CGPoint(x: right.x - v, y: right.y + h), control1: right, control2: right)
        path.addLine(to: CGPoint(x: bottom.x + v, y: bottom.y - h))
        path.addCurve(to: CGPoint(x: bottom.x - v, y: bottom.y - h), control1: bottom, control2: bottom)
        path.addLine(to: CGPoint(x: left.x + v, y: left.y + h))
        path.addCurve(to: CGPoint(x: left.x + v, y: left.y - h), control1: left, control2: left)
        path.addLine(to: CGPoint(x: top.x - v, y: top.y + h))
        path.addCurve(to: CGPoint(x: top.x + v, y: top.y + h), control1: top, control2: top)
        path.closeSubpath()
        return path
    }

    private mutating func shape(_ outline: CGPath, _ element: Element, _ rough: inout Rough) {
        fill(outline, element, &rough)
        let path = CGMutablePath()
        rough.outline(outline, into: path)
        stroke(path, element)
    }

    private mutating func fill(_ shape: CGPath, _ element: Element, _ rough: inout Rough) {
        guard let ink = element.fill else { return }
        guard ["hachure", "cross-hatch", "zigzag"].contains(element.fillStyle) else {
            layers.append(Layer(path: shape, ink: ink, paint: .fill))
            return
        }
        let gap = element.strokeWidth * 4
        var paths = rough.hatch(shape.boundingBox, gap: gap, degrees: -41)
        if element.fillStyle == "cross-hatch" { paths += rough.hatch(shape.boundingBox, gap: gap, degrees: 49) }
        // Clipped once, for all its lines.
        layers.append(Layer(paths: paths, ink: ink, paint: .stroke(width: max(element.strokeWidth / 2, 0.5), dash: []), clip: shape))
    }

    private mutating func stroke(_ path: CGPath, _ element: Element) {
        guard let ink = element.stroke else { return }
        let width = element.strokeWidth + (element.strokeStyle == "solid" ? 0 : 0.5)
        let dash: [CGFloat] = element.strokeStyle == "dashed" ? [8, 8 + width] : element.strokeStyle == "dotted" ? [1.5, 6 + width] : []
        layers.append(Layer(path: path, ink: ink, paint: .stroke(width: width, dash: dash)))
        let reach = width / 2 + 2 * element.roughness
        bounds = bounds.insetBy(dx: -reach, dy: -reach)
    }

    // MARK: Lines and arrows

    /// What a closed line fills. The system's fill slows with the square of a path's crossings: one of
    /// over a hundred points is filled along some of them, straight, so what it costs is known.
    private static func filled(_ path: CGPath, _ points: [CGPoint]) -> CGPath {
        guard points.count > 100 else { return path }
        let some = CGMutablePath()
        some.addLines(between: stride(from: 0, to: points.count, by: (points.count + 99) / 100).map { points[$0] })
        some.closeSubpath()
        return some
    }

    private static func closes(_ points: [CGPoint]) -> Bool {
        guard points.count > 2, let first = points.first, let last = points.last else { return false }
        return hypot(first.x - last.x, first.y - last.y) <= 8
    }

    private mutating func linear(_ element: Element, _ rough: inout Rough) {
        let points = element.points
        let curved = element.isRound && !element.isElbow && points.count > 2
        // The line itself, exactly, for its fill.
        let exact = CGMutablePath()
        if curved { Rough.smooth([points[0]] + points + [points[points.count - 1]], into: exact) } else { exact.addLines(between: points) }
        if Self.closes(points) { fill(Self.filled(exact, points), element, &rough) }
        let path = CGMutablePath()
        if element.isElbow {
            rough.outline(Self.elbow(points), into: path)
        } else if curved {
            rough.curve(through: points, into: path)
        } else {
            for (a, b) in zip(points, points.dropFirst()) { rough.line(a, b, into: path) }
        }
        stroke(path, element)
        // A curve bulges past its points.
        bounds = bounds.union(exact.boundingBoxOfPath.insetBy(dx: -element.strokeWidth, dy: -element.strokeWidth))
        if let end = element.raw["endArrowhead"] as? String ?? Self.defaultHead(element) {
            head(end, tip: points[points.count - 1], from: Self.before(points, curved: curved), element, &rough)
        }
        if let start = element.raw["startArrowhead"] as? String {
            head(start, tip: points[0], from: Self.before(points.reversed(), curved: curved), element, &rough)
        }
    }

    /// An arrow that does not say has a head at its end; `null` says none.
    private static func defaultHead(_ element: Element) -> String? {
        element.type == "arrow" && element.raw["endArrowhead"] == nil ? "arrow" : nil
    }

    private static func elbow(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        path.move(to: points[0])
        for index in 1..<points.count {
            let corner = points[index]
            guard index + 1 < points.count else {
                path.addLine(to: corner)
                break
            }
            let a = points[index - 1], b = points[index + 1]
            let before = hypot(corner.x - a.x, corner.y - a.y), after = hypot(b.x - corner.x, b.y - corner.y)
            let r = min(16, before / 2, after / 2)
            guard r > 0 else { continue }
            path.addLine(to: CGPoint(x: corner.x - (corner.x - a.x) / before * r, y: corner.y - (corner.y - a.y) / before * r))
            path.addQuadCurve(to: CGPoint(x: corner.x + (b.x - corner.x) / after * r, y: corner.y + (b.y - corner.y) / after * r), control: corner)
        }
        return path
    }

    /// A place on the last part of a line, before its tip: where its head points from.
    private static func before(_ points: [CGPoint], curved: Bool) -> CGPoint {
        let tip = points[points.count - 1], last = points[points.count - 2]
        guard curved else {
            // Points on the tip itself give no direction.
            return points.dropLast().last { hypot($0.x - tip.x, $0.y - tip.y) > 0.5 } ?? last
        }
        let a = points[points.count - 3]
        let c1 = CGPoint(x: last.x + (tip.x - a.x) / 6, y: last.y + (tip.y - a.y) / 6)
        let c2 = CGPoint(x: tip.x + (last.x - tip.x) / 6, y: tip.y + (last.y - tip.y) / 6)
        let t: CGFloat = 0.3, u = 1 - t
        return CGPoint(x: u * u * u * last.x + 3 * u * u * t * c1.x + 3 * u * t * t * c2.x + t * t * t * tip.x,
                       y: u * u * u * last.y + 3 * u * u * t * c1.y + 3 * u * t * t * c2.y + t * t * t * tip.y)
    }

    private mutating func head(_ kind: String, tip: CGPoint, from: CGPoint, _ element: Element, _ rough: inout Rough) {
        let length = hypot(tip.x - from.x, tip.y - from.y)
        guard length > 0.01, let ink = element.stroke else { return }
        let nx = (tip.x - from.x) / length, ny = (tip.y - from.y) / length
        let isDiamond = kind.hasPrefix("diamond"), isCrowfoot = kind.hasPrefix("crowfoot")
        let size: CGFloat = kind == "arrow" ? 25 : isDiamond ? 12 : isCrowfoot ? 20 : 15
        let reach = min(size, length * (isDiamond ? 0.25 : 0.5))
        let back = CGPoint(x: tip.x - nx * reach, y: tip.y - ny * reach)
        func turned(_ degrees: CGFloat) -> CGPoint {
            let angle = degrees * CGFloat.pi / 180
            let dx = back.x - tip.x, dy = back.y - tip.y
            return CGPoint(x: tip.x + dx * cos(angle) - dy * sin(angle), y: tip.y + dx * sin(angle) + dy * cos(angle))
        }
        let path = CGMutablePath()
        var filled: CGPath?
        switch kind {
        case "bar":
            rough.line(turned(90), turned(-90), into: path)
        case "dot", "circle", "circle_outline":
            let diameter = max(reach + element.strokeWidth - 2, 1)
            let circle = CGRect(x: tip.x - diameter / 2, y: tip.y - diameter / 2, width: diameter, height: diameter)
            path.addEllipse(in: circle)
            if kind != "circle_outline" { filled = path }
        case "triangle", "triangle_outline":
            path.addLines(between: [tip, turned(-25), turned(25)])
            path.closeSubpath()
            if kind == "triangle" { filled = path }
        case "diamond", "diamond_outline":
            path.addLines(between: [tip, turned(-25), CGPoint(x: tip.x - nx * reach * 2, y: tip.y - ny * reach * 2), turned(25)])
            path.closeSubpath()
            if kind == "diamond" { filled = path }
        case "crowfoot_one", "crowfoot_many", "crowfoot_one_or_many":
            // The toes spread towards the tip; the bar of "one" is across the line.
            let wide = CGPoint(x: -ny * reach * 0.45, y: nx * reach * 0.45)
            if kind != "crowfoot_one" {
                rough.line(back, CGPoint(x: tip.x + wide.x, y: tip.y + wide.y), into: path)
                rough.line(back, CGPoint(x: tip.x - wide.x, y: tip.y - wide.y), into: path)
            }
            if kind != "crowfoot_many" {
                rough.line(CGPoint(x: back.x + wide.x, y: back.y + wide.y), CGPoint(x: back.x - wide.x, y: back.y - wide.y), into: path)
            }
        default:
            rough.line(turned(-20), tip, into: path)
            rough.line(turned(20), tip, into: path)
        }
        if let filled { layers.append(Layer(path: filled, ink: ink, paint: .fill)) }
        layers.append(Layer(path: path, ink: ink, paint: .stroke(width: element.strokeWidth, dash: [])))
        bounds = bounds.union(path.boundingBoxOfPath.insetBy(dx: -element.strokeWidth - 2, dy: -element.strokeWidth - 2))
    }

    // MARK: Pictures

    private static func image(_ element: Element, _ pictures: inout Pictures) -> CGImage? {
        guard let id = element.raw["fileId"] as? String, let picture = pictures.picture(id) else { return nil }
        guard let crop = element.raw["crop"] as? [String: Any],
              let x = Element.number(crop["x"]), let y = Element.number(crop["y"]),
              let width = Element.number(crop["width"]), let height = Element.number(crop["height"]),
              let natural = Element.number(crop["naturalWidth"]), natural > 0 else { return picture }
        let scale = CGFloat(picture.width) / natural
        return picture.cropping(to: CGRect(x: x * scale, y: y * scale, width: width * scale, height: height * scale)) ?? picture
    }

    // MARK: Drawing

    func draw(in context: CGContext, dark: Bool) {
        context.saveGState()
        defer { context.restoreGState() }
        if let clip { context.clip(to: clip) }
        if angle != 0 {
            context.translateBy(x: center.x, y: center.y)
            context.rotate(by: angle)
            context.translateBy(x: -center.x, y: -center.y)
        }
        let faded = opacity < 1
        if faded {
            context.setAlpha(opacity)
            context.beginTransparencyLayer(in: level, auxiliaryInfo: nil)
        }
        defer { if faded { context.endTransparencyLayer() } }
        if let gap {
            // All but the gap.
            context.addRect(bounds.insetBy(dx: -100, dy: -100))
            context.addRect(gap)
            context.clip(using: .evenOdd)
        }
        for layer in layers {
            context.saveGState()
            if let clip = layer.clip {
                context.addPath(clip)
                context.clip()
            }
            let color = layer.ink.color(dark: dark)
            switch layer.paint {
            case .fill:
                context.setFillColor(color)
            case .stroke(let width, let dash):
                context.setStrokeColor(color)
                context.setLineWidth(width)
                context.setLineCap(.round)
                context.setLineJoin(.round)
                if !dash.isEmpty { context.setLineDash(phase: 0, lengths: dash) }
            }
            for path in layer.paths {
                context.addPath(path)
                if case .fill = layer.paint { context.fillPath() } else { context.strokePath() }
            }
            context.restoreGState()
        }
        if let image {
            context.saveGState()
            context.translateBy(x: image.box.midX, y: image.box.midY)
            context.scaleBy(x: image.flip.width, y: -image.flip.height)
            context.draw(image.image, in: CGRect(x: -image.box.width / 2, y: -image.box.height / 2, width: image.box.width, height: image.box.height))
            context.restoreGState()
        }
        if let lettering {
            context.setFillColor(lettering.ink.color(dark: dark))
            lettering.lines.draw(in: lettering.box, align: lettering.align, vertical: lettering.vertical, context: context)
        }
    }
}
