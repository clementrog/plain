import AppKit
import zlib

/// The page on the terminal's screen, as pictures (the Kitty graphics protocol). What the terminal
/// already holds is not sent again, only put where it goes now, to the pixel: typing sends the lines of
/// pixels that changed, Return moves what is below it, scrolling sends what comes into view.
final class PaneScreen {
    /// How the terminal takes pictures.
    enum Way {
        /// In a file, which costs next to nothing.
        case files
        /// In the codes themselves: it is on another machine, or takes no files.
        case inline
        /// In the codes too, and a cell holds one picture only. xterm.js, in VS Code and Cursor, forgets a
        /// picture that is moved or covered; WezTerm draws each twice as often with every one placed over it,
        /// until its memory is full. So nothing is moved: the rows of cells that changed are sent again.
        case cells
    }
    private let way: Way
    let columns: Int, rows: Int
    /// In pixels. Only VS Code's has half ones: its pixels are points.
    let cell: (width: Double, height: Double)
    /// Pixels per point. Terminals give their size in the screen's own pixels, and a cell this tall is
    /// one of a Retina screen. VS Code gives it in points.
    let scale: CGFloat
    /// The page in points.
    var size: NSSize { NSSize(width: CGFloat(width) / scale, height: CGFloat(height) / scale) }
    /// The page in pixels, and the bytes of a line of them.
    private let width: Int, height: Int, length: Int

    /// Where the terminal holds a line of pixels.
    private struct Spot { var picture: Int, line: Int }
    /// Lines of pixels one under the other: where they are in the page, and where the terminal holds them.
    private struct Strip: Equatable {
        var y: Int, height: Int, picture: Int, line: Int
        func moved(_ by: Int) -> Strip { Strip(y: y + by, height: height, picture: picture, line: line) }
        /// The part of it from one line of the page to another.
        func within(_ from: Int, _ to: Int) -> Strip? {
            let top = max(y, from), bottom = min(y + height, to)
            return bottom > top ? Strip(y: top, height: bottom - top, picture: picture, line: line + top - y) : nil
        }
        func goesOn(in next: Strip) -> Bool { next.picture == picture && next.y == y + height && next.line == line + height }
    }

    /// What to draw the next page in, and the last page drawn.
    private var next: NSBitmapImageRep, last: NSBitmapImageRep
    /// Every line of that page, by its pixels, and a line with nothing on it.
    private var lines: [UInt64] = []
    /// Where the terminal holds each of them.
    private var from: [Spot?] = []
    private let empty: UInt64
    /// What the terminal holds: every picture by its lines, and every line that has something on it.
    private var pictures: [Int: [UInt64]] = [:], spots: [UInt64: [Spot]] = [:]
    /// The last page, and what a scroll under way still shows of the ones before it, above and below.
    private var page: [Strip] = [], around: [Strip] = []
    /// The picture on each row of cells, when a cell holds one.
    private var shown: [Int]
    /// What the terminal shows, each strip under a number.
    private var placed: [(number: Int, strip: Strip)] = []
    /// Not the numbers another program in this terminal is likely to use.
    private static var count = 0x504C_0000
    /// The file the last pictures were sent in, by this screen or the one before. The terminal deletes it
    /// once it has read it, and answers after that: only then may it be forgotten.
    private static var sent: String?

    struct Color: Equatable {
        var red: UInt8, green: UInt8, blue: UInt8
        var isDark: Bool { 299 * Int(red) + 587 * Int(green) + 114 * Int(blue) < 128_000 }
    }
    /// The terminal's background.
    private let background: Color

    init?(columns: Int, rows: Int, cell: (width: Double, height: Double), background: Color, way: Way, points: Bool) {
        self.background = background
        scale = !points && cell.height >= 24 ? 2 : 1
        shown = [Int](repeating: 0, count: max(rows, 0))
        self.way = way
        self.columns = columns
        self.rows = rows
        self.cell = cell
        width = Int((Double(columns) * cell.width).rounded())
        height = Int((Double(rows) * cell.height).rounded())
        length = width * 4
        let (width, height, length) = (width, height, length)
        func bitmap() -> NSBitmapImageRep? {
            NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: length, bitsPerPixel: 32)
        }
        guard columns > 0, rows > 0, let next = bitmap(), let last = bitmap() else { return nil }
        (self.next, self.last) = (next, last)
        empty = [UInt8](repeating: 0, count: length).withUnsafeBufferPointer { Self.key($0.baseAddress!, length) }
        next.size = size
        last.size = size
    }

    /// The codes that send one picture of this size, in a file the terminal deletes.
    static func send(_ file: String, id: Int, width: Int, height: Int, action: String = "t") -> String {
        "\u{1B}_Ga=\(action),f=32,t=t,i=\(id),s=\(width),v=\(height);\(Data(file.utf8).base64EncodedString())\u{1B}\\"
    }

    /// The codes that send one picture in themselves, compressed, in pieces as small as the protocol asks for.
    static func send(_ pixels: [UInt8], _ keys: String) -> String {
        var size = compressBound(uLong(pixels.count))
        var packed = [UInt8](repeating: 0, count: Int(size))
        // It cannot fail: there is room for it.
        compress2(&packed, &size, pixels, uLong(pixels.count), 1)
        let text = Data(packed[..<Int(size)]).base64EncodedData()
        return stride(from: 0, to: text.count, by: 4096).map { at in
            let end = min(at + 4096, text.count)
            return "\u{1B}_G\(at == 0 ? "\(keys),f=32,o=z," : "")m=\(end < text.count ? 1 : 0);\(String(decoding: text[at..<end], as: UTF8.self))\u{1B}\\"
        }.joined()
    }

    /// Lines of a page, as they are sent.
    private func pixels(_ lines: some Collection<Int>, of page: UnsafePointer<UInt8>) -> [UInt8] {
        [UInt8](unsafeUninitializedCapacity: lines.count * length) { buffer, count in
            for (index, y) in lines.enumerated() { settle(page + y * length, into: buffer.baseAddress! + index * length, length) }
            count = lines.count * length
        }
    }

    /// A new file of the user's own. The terminal only takes one with these words in its name.
    static func file(_ fill: (Int32) -> Bool) -> String? {
        let path = NSTemporaryDirectory() + "tty-graphics-protocol-plain-" + UUID().uuidString
        let file = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard file >= 0 else { return nil }
        defer { close(file) }
        guard fill(file) else {
            unlink(path)
            return nil
        }
        return path
    }

    /// Draws the page and gives the codes that send what the terminal does not hold of it, or nil when they
    /// could not be written. `show` puts it on the screen. `scrolled` is how far down, in pixels, the page
    /// went since the last one: it glides there.
    func draw(scrolled: Int, _ draw: (NSBitmapImageRep) -> Void) -> String? {
        guard let new = next.bitmapData, let old = last.bitmapData else { return nil }
        // Nothing of an earlier page shows through this one.
        memset(new, 0, length * height)
        draw(next)
        let known = lines
        let lines = (0..<height).map { y in
            known.isEmpty || memcmp(new + y * length, old + y * length, length) != 0 ? Self.key(new + y * length, length) : known[y]
        }
        if way == .cells {
            let codes = changed(new, lines)
            self.lines = lines
            swap(&next, &last)
            return codes
        }
        var (from, fresh) = held(lines)
        var codes = ""
        if !fresh.isEmpty {
            Self.count += 1
            if way == .inline {
                codes = Self.send(pixels(fresh, of: new), "a=t,i=\(Self.count),s=\(width),v=\(fresh.count)")
            } else if let path = file(fresh, of: new) {
                Self.forgetFile()
                Self.sent = path
                codes = Self.send(path, id: Self.count, width: width, height: fresh.count)
            } else {
                // No room for it on the disk: this page is not shown, and the next one tries again.
                return nil
            }
            pictures[Self.count] = fresh.map { lines[$0] }
            for (line, y) in fresh.enumerated() {
                let spot = Spot(picture: Self.count, line: line)
                from[y] = spot
                if lines[y] != empty { spots[lines[y], default: []].append(spot) }
            }
        }
        let before = page
        page = []
        for (y, spot) in from.enumerated() {
            guard let spot else { continue }
            let strip = Strip(y: y, height: 1, picture: spot.picture, line: spot.line)
            if let above = page.last, above.goesOn(in: strip) { page[page.count - 1].height += 1 } else { page.append(strip) }
        }
        if scrolled != 0 { glide(scrolled, from: before) }
        (self.lines, self.from) = (lines, from)
        swap(&next, &last)
        return codes
    }

    /// Lines of a page, in a file to send.
    private func file(_ lines: [Int], of page: UnsafePointer<UInt8>) -> String? {
        Self.file { file in
            // Many lines in one write.
            stride(from: 0, to: lines.count, by: 64).allSatisfy { first in
                pixels(lines[first..<min(first + 64, lines.count)], of: page).withUnsafeBytes { bytes in
                    var done = 0
                    while done < bytes.count {
                        let count = write(file, bytes.baseAddress! + done, bytes.count - done)
                        guard count > 0 else { return false }
                        done += count
                    }
                    return true
                }
            }
        }
    }

    /// The codes that show the rows of cells that changed, each run of them in a picture of its own, over
    /// what was there.
    private func changed(_ page: UnsafePointer<UInt8>, _ lines: [UInt64]) -> String {
        // Two rows at a time: one may end in the middle of a pixel.
        func pixels(_ row: Int, _ end: Int) -> Range<Int> {
            Int((Double(row) * cell.height).rounded())..<Int((Double(end) * cell.height).rounded())
        }
        var codes = "", row = 0
        let before = Set(shown)
        while row < rows {
            var end = row
            while end < rows, case let next = min(end + 2, rows), self.lines.isEmpty || lines[pixels(end, next)] != self.lines[pixels(end, next)] { end = next }
            if end > row {
                let part = pixels(row, end)
                Self.count += 1
                for row in row..<end {
                    shown[row] = Self.count
                    codes += "\u{1B}[\(row + 1);1H\u{1B}[2K"
                }
                codes += "\u{1B}[\(row + 1);1H" + Self.send(self.pixels(part, of: page), "a=T,i=\(Self.count),s=\(width),v=\(part.count),c=\(columns),r=\(end - row),C=1,q=1")
            }
            row = end + 2
        }
        return codes + before.subtracting(shown).sorted().filter { $0 > 0 }.map { "\u{1B}_Ga=d,d=I,i=\($0)\u{1B}\\" }.joined()
    }

    /// Where the terminal holds each line of a page, and the lines to send.
    private func held(_ lines: [UInt64]) -> (from: [Spot?], fresh: [Int]) {
        var from = [Spot?](repeating: nil, count: height)
        // Where the strip above goes on, past what was typed in between: looked at first.
        var likely: Spot?
        var y = 0
        while y < height {
            var best: (spot: Spot, height: Int)?
            if lines[y] != empty {
                func look(at spot: Spot) {
                    guard let picture = pictures[spot.picture], spot.line < picture.count else { return }
                    var run = 0
                    while y + run < height, spot.line + run < picture.count, picture[spot.line + run] == lines[y + run] { run += 1 }
                    if run > best?.height ?? 0 { best = (spot, run) }
                }
                if let likely { look(at: likely) }
                for spot in (spots[lines[y]] ?? []).suffix(12) { look(at: spot) }
                // A strip costs more than a few lines do. But what is in its place already stays there.
                if let found = best, found.height < Int(cell.height) / 4 {
                    best = nil
                    if !self.lines.isEmpty, self.lines[y] == lines[y], let here = self.from[y] { look(at: here) }
                }
            }
            guard let best, let picture = pictures[best.spot.picture] else {
                likely?.line += 1
                y += 1
                continue
            }
            // Up too: a line like many others may have been looked for in the wrong places.
            var up = 0
            while up < min(y, best.spot.line), from[y - up - 1] == nil, picture[best.spot.line - up - 1] == lines[y - up - 1] { up += 1 }
            for line in -up..<best.height { from[y + line] = Spot(picture: best.spot.picture, line: best.spot.line + line) }
            y += best.height
            likely = Spot(picture: best.spot.picture, line: best.spot.line + best.height)
        }
        var fresh: [Int] = []
        for y in 0..<height where from[y] == nil && lines[y] != empty {
            // Little between two parts to send, or nothing on it: they go as one.
            if let above = fresh.last, y - above > 1 {
                let between = above + 1..<y
                if between.count < Int(cell.height) / 2 || between.count < 4 * Int(cell.height) && between.allSatisfy({ from[$0] == nil }) {
                    for line in between { from[line] = nil }
                    fresh += between
                }
            }
            fresh.append(y)
        }
        return (from, fresh)
    }

    // MARK: Scrolling

    /// How far the page still had to go at `moved`, in pixels: it shows that much lower than it was drawn.
    private var behind = 0.0, moved = 0.0
    /// The time in which most of the way is gone. Longer when the wheel turns slowly: the page then still
    /// moves when the next step comes, and does not go by jerks.
    private var pace = quick
    private static let quick = 0.025, slow = 0.06
    static let frame = 1.0 / 60
    private var left: Int { Int((behind * exp((moved - ProcessInfo.processInfo.systemUptime) / pace)).rounded()) }
    var gliding: Bool { behind != 0 }

    /// The page went `scrolled` down from the one before: it starts where that one is seen, and what it
    /// leaves stays in view until it is gone. It needs no drawing on the way.
    private func glide(_ scrolled: Int, from before: [Strip]) {
        // By what both show, if anything: the text above may have found its height in the meantime.
        var by = scrolled, most = 0
        for strip in page {
            for old in before where old.picture == strip.picture {
                let common = min(old.line + old.height, strip.line + strip.height) - max(old.line, strip.line)
                if common > most { (most, by) = (common, old.y - old.line - strip.y + strip.line) }
            }
        }
        guard abs(by) < height else { return arrive() }
        behind = Double(left + by)
        // The first step shows at once.
        let now = ProcessInfo.processInfo.systemUptime - Self.frame
        pace = now - moved < 0.25 ? min(max((now - moved) * 0.6, Self.quick), Self.slow) : Self.quick
        moved = now
        let old = (around + before).map { $0.moved(-by) }
        around = old.compactMap { $0.within(-abs(left) - 1, 0) } + old.compactMap { $0.within(height, height + abs(left) + 1) }
    }

    /// Where it goes, at once.
    func arrive() { (behind, around) = (0, []) }

    // MARK: Showing

    /// The codes that put the page on the screen, where it is by now: none when it is there.
    func show() -> String {
        // There, a page is shown as it is sent.
        if way == .cells { return "" }
        let left = left, tall = Int(cell.height)
        if left == 0 { arrive() }
        var strips: [Strip] = []
        for strip in (around + page).compactMap({ $0.moved(left).within(0, height) }).sorted(by: { $0.y < $1.y }) {
            if let above = strips.last, above.goesOn(in: strip) { strips[strips.count - 1].height += strip.height } else { strips.append(strip) }
        }
        var old = placed, codes = ""
        placed = []
        // As they are, then moved, then new.
        let still = strips.filter { strip in old.contains { $0.strip == strip } }
        for strip in still { placed.append(old.remove(at: old.firstIndex { $0.strip == strip }!)) }
        for strip in strips where !still.contains(strip) {
            let number: Int
            if let index = old.firstIndex(where: { $0.strip.picture == strip.picture }) {
                number = old.remove(at: index).number
            } else {
                numbers += 1
                number = numbers
            }
            placed.append((number, strip))
            // As wide as the pane, and as high as that makes it: another device may show it with other cells.
            codes += "\u{1B}[\(strip.y / tall + 1);1H\u{1B}_Ga=p,i=\(strip.picture),p=\(number),x=0,y=\(strip.line),w=\(width),h=\(strip.height),"
                + "Y=\(strip.y % tall),c=\(columns),C=1,q=1\u{1B}\\"
        }
        for gone in old { codes += "\u{1B}_Ga=d,d=i,i=\(gone.strip.picture),p=\(gone.number)\u{1B}\\" }
        // A few pages stay with the terminal, for the way back. The oldest goes first.
        let used = Set((page + around).map(\.picture))
        var kept = pictures.values.reduce(0) { $0 + $1.count }
        for picture in pictures.keys.sorted() where kept > 4 * height && !used.contains(picture) {
            let gone = pictures.removeValue(forKey: picture)!
            kept -= gone.count
            for line in Set(gone) where line != empty {
                spots[line]?.removeAll { $0.picture == picture }
                if spots[line]?.isEmpty == true { spots[line] = nil }
            }
            codes += "\u{1B}_Ga=d,d=I,i=\(picture)\u{1B}\\"
        }
        return codes
    }
    private var numbers = 0

    /// A line as it is sent. Nothing drawn: nothing, and the terminal's own background shows. Drawn over it
    /// in part, as the edge of a letter: mixed with it here. Rex 1.0 mixes a light pixel too dark.
    private func settle(_ from: UnsafePointer<UInt8>, into to: UnsafeMutablePointer<UInt8>, _ length: Int) {
        let under = (UInt32(background.red), UInt32(background.green), UInt32(background.blue))
        let pixels = UnsafeRawPointer(from).assumingMemoryBound(to: UInt32.self)
        let mixed = UnsafeMutableRawPointer(to).assumingMemoryBound(to: UInt32.self)
        for index in 0..<length / 4 {
            // Red in the lowest byte, alpha in the highest. Nearly all are empty or solid, and go as they are.
            let pixel = pixels[index], alpha = pixel >> 24
            guard alpha > 0, alpha < 255 else {
                mixed[index] = alpha == 0 ? 0 : pixel
                continue
            }
            // AppKit's pixels are already dimmed by their alpha.
            let left = 255 - alpha
            let red = min(255, (pixel & 255) &+ (under.0 &* left &+ 127) / 255)
            let green = min(255, (pixel >> 8 & 255) &+ (under.1 &* left &+ 127) / 255)
            let blue = min(255, (pixel >> 16 & 255) &+ (under.2 &* left &+ 127) / 255)
            mixed[index] = red | green << 8 | blue << 16 | 255 << 24
        }
    }

    static func forgetFile() {
        if let sent { unlink(sent) }
        sent = nil
    }

    private static func key(_ pixels: UnsafePointer<UInt8>, _ length: Int) -> UInt64 {
        var hash: UInt64 = 0x9E37_79B9_7F4A_7C15
        let bytes = UnsafeRawPointer(pixels)
        for index in 0..<length / 8 {
            hash = (hash ^ bytes.loadUnaligned(fromByteOffset: index * 8, as: UInt64.self)) &* 0xD6E8_FEB8_6659_FD93
            hash ^= hash >> 32
        }
        if length % 8 != 0 { hash = (hash ^ UInt64(bytes.loadUnaligned(fromByteOffset: length - 4, as: UInt32.self))) &* 0xD6E8_FEB8_6659_FD93 }
        return hash
    }
}
