import Foundation

/// The terminal `Plain --pane` runs in: set up for it, written to, and left as it was found on every
/// exit, a crash too. See PaneSession.swift.
enum PaneTerminal {
    /// The other screen, no cursor, the Kitty keyboard, the mouse in pixels, focus, paste in brackets,
    /// and word of a change between light and dark.
    private static let enterCodes = "\u{1B}[?1049h\u{1B}[2J\u{1B}[?25l\u{1B}[>1u\u{1B}[?1002;1006;1016;1004;2004;2031h"
    /// The same taken back, last first, with every picture on that screen.
    private static let leaveCodes = "\u{1B}[?2026l\u{1B}_Ga=d,d=A,q=2\u{1B}\\\u{1B}[?2031;2004;1004;1016;1006;1002l\u{1B}[<u\u{1B}[0m\u{1B}[?25h\u{1B}[?1049l"

    // Read by the signal handler, which may take no lock and allocate nothing: plain memory, made before.
    private static let found = UnsafeMutablePointer<termios>.allocate(capacity: 1)
    private static let isSet = UnsafeMutablePointer<sig_atomic_t>.allocate(capacity: 1)
    private static let leave = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: leaveCodes.utf8.count)

    /// False when stdin or stdout is not a terminal.
    static func enter() -> Bool {
        isSet.pointee = 0
        _ = leave.initialize(from: leaveCodes.utf8)
        guard isatty(STDOUT_FILENO) == 1, tcgetattr(STDIN_FILENO, found) == 0 else { return false }
        var raw = found.pointee
        cfmakeraw(&raw)
        guard tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw) == 0 else { return false }
        isSet.pointee = 1
        atexit { PaneTerminal.restore() }
        for name in [SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT, SIGFPE, SIGSYS, SIGQUIT] {
            signal(name) { name in
                PaneTerminal.restore()
                signal(name, SIG_DFL)
                raise(name)
            }
        }
        // What the system logs would land on the page.
        let nowhere = open("/dev/null", O_WRONLY)
        if nowhere >= 0 { dup2(nowhere, STDERR_FILENO) }
        write(enterCodes)
        return true
    }

    static func restore() {
        guard isSet.pointee == 1 else { return }
        isSet.pointee = 0
        write(UnsafeRawBufferPointer(leave))
        tcsetattr(STDIN_FILENO, TCSAFLUSH, found)
    }

    static func write(_ codes: String) {
        var codes = codes
        codes.withUTF8 { write(UnsafeRawBufferPointer($0)) }
    }

    private static func write(_ bytes: UnsafeRawBufferPointer) {
        var done = 0
        while done < bytes.count {
            let count = Darwin.write(STDOUT_FILENO, bytes.baseAddress! + done, bytes.count - done)
            if count > 0 { done += count } else if errno != EINTR && errno != EAGAIN { return }
        }
    }

    /// The pane's size in cells and in pixels: 0 pixels when the terminal does not say. Nil when it says nothing.
    static func size() -> (columns: Int, rows: Int, width: Int, height: Int)? {
        var size = winsize()
        guard ioctl(STDOUT_FILENO, TIOCGWINSZ, &size) == 0, size.ws_col > 0, size.ws_row > 0 else { return nil }
        return (Int(size.ws_col), Int(size.ws_row), Int(size.ws_xpixel), Int(size.ws_ypixel))
    }
}

/// What the terminal sent.
enum PaneInput: Equatable {
    case text(String)
    /// A key that types nothing, by its name, with what is held: "left", "shift+left", "ctrl+s", "cmd+z".
    case key(String)
    case paste(String)
    enum Mouse { case down, drag, up }
    /// In pixels from the pane's top left corner, or in cells: see `cells`. `held`: with ⌥ or ⌃.
    case mouse(Mouse, x: Int, y: Int, shift: Bool, held: Bool)
    /// Rows down, or up when negative.
    case wheel(Int)
    case focus(Bool)
    case dark(Bool)
    /// The colour of its background.
    case background(PaneScreen.Color)
    /// The terminal has read everything written before it was asked.
    case ready
    /// What it says of a picture: "OK", or what is wrong.
    case picture(String)
    /// It tells where the mouse is by cells, not by pixels.
    case cells
    /// It has the Kitty keyboard: Esc comes as a code there, never as one byte.
    case keyboard
    /// One cell of it, in pixels.
    case cell(width: Int, height: Int)
    /// Its name and version.
    case version(String)
    /// The terminal is gone.
    case closed
}

/// Reads what a terminal sends. A sequence cut between two reads waits for its end.
struct PaneReader {
    private var bytes: [UInt8] = []
    private var keyboard = false

    mutating func read(_ new: some Sequence<UInt8>) -> [PaneInput] {
        bytes += new
        var found: [PaneInput] = []
        var at = 0
        while at < bytes.count, let (end, input) = next(at) {
            if case .keyboard? = input {
                keyboard = true
            } else if case .text(let more)? = input, case .text(let text)? = found.last {
                found[found.count - 1] = .text(text + more)
            } else if let input {
                found.append(input)
            }
            at = end
        }
        bytes.removeFirst(at)
        return found
    }

    /// Esc came, and nothing after it yet. Without the Kitty keyboard, that may be the key.
    var endsInEscape: Bool { bytes == [0x1B] && !keyboard }
    mutating func escape() -> PaneInput {
        bytes = []
        return .key("escape")
    }

    private static let keys: [UInt8: String] = [0x0D: "enter", 0x0A: "enter", 0x09: "tab", 0x7F: "backspace", 0x08: "backspace"]

    /// The input that starts here and where it ends, or nil when it is not all there yet.
    private func next(_ start: Int) -> (Int, PaneInput?)? {
        let first = bytes[start]
        if first == 0x1B { return sequence(start) }
        if let name = Self.keys[first] { return (start + 1, .key(name)) }
        // A terminal without the Kitty keyboard sends ctrl and a letter as one byte.
        if first < 0x20 { return (start + 1, first > 0 && first < 27 ? .key("ctrl+" + String(UnicodeScalar(first + 96))) : nil) }
        let length = first < 0x80 ? 1 : first < 0xE0 ? 2 : first < 0xF0 ? 3 : 4
        guard start + length <= bytes.count else { return nil }
        return (start + length, .text(String(decoding: bytes[start..<start + length], as: UTF8.self)))
    }

    private func sequence(_ start: Int) -> (Int, PaneInput?)? {
        guard start + 1 < bytes.count else { return nil }
        switch bytes[start + 1] {
        case UInt8(ascii: "["): break
        case UInt8(ascii: "_"), UInt8(ascii: "]"), UInt8(ascii: "P"):
            // Up to its end, ESC \, or BEL after ESC ].
            var end = start + 2
            while end < bytes.count, bytes[end] != 0x07, bytes[end] != 0x1B { end += 1 }
            guard end < bytes.count, bytes[end] == 0x07 || end + 1 < bytes.count else { return nil }
            let body = String(decoding: bytes[start + 2..<end], as: UTF8.self)
            let after = bytes[end] == 0x07 ? end + 1 : end + 2
            if bytes[start + 1] == UInt8(ascii: "]") { return (after, Self.background(body).map { .background($0) }) }
            if bytes[start + 1] == UInt8(ascii: "P") { return (after, body.hasPrefix(">|") ? .version(String(body.dropFirst(2))) : nil) }
            guard bytes[start + 1] == UInt8(ascii: "_"), body.hasPrefix("G"), let semicolon = body.firstIndex(of: ";") else { return (after, nil) }
            return (after, .picture(String(body[body.index(after: semicolon)...])))
        case UInt8(ascii: "O"): return start + 2 < bytes.count ? (start + 3, nil) : nil
        // Esc, and what the terminal says right after it.
        case 0x1B: return (start + 1, .key("escape"))
        // ⌥ and a key, without the Kitty keyboard.
        default: return (start + 2, Self.keys[bytes[start + 1]].map { .key("alt+" + $0) })
        }
        guard let last = bytes[(start + 2)...].firstIndex(where: { $0 >= 0x40 && $0 <= 0x7E }) else { return nil }
        let body = String(decoding: bytes[start + 2..<last], as: UTF8.self)
        if bytes[last] == UInt8(ascii: "~"), body == "200" {
            let close = Array("\u{1B}[201~".utf8)
            guard let end = bytes[(last + 1)...].indices.first(where: { bytes[$0] == 0x1B && bytes[$0...].starts(with: close) }) else { return nil }
            // A terminal may send a line end as Return.
            let text = String(decoding: bytes[last + 1..<end], as: UTF8.self)
                .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            return (end + close.count, .paste(text))
        }
        return (last + 1, Self.input(body, Character(UnicodeScalar(bytes[last]))))
    }

    /// `11;rgb:1010/1616/2323`, with one to four digits for each.
    private static func background(_ body: String) -> PaneScreen.Color? {
        guard body.hasPrefix("11;rgb:") else { return nil }
        let parts = body.dropFirst(7).split(separator: "/").compactMap { part in
            UInt32(part, radix: 16).flatMap { part.count <= 4 ? UInt8(($0 * 255 + (1 << (4 * part.count)) / 2) / ((1 << (4 * part.count)) - 1)) : nil }
        }
        return parts.count == 3 ? PaneScreen.Color(red: parts[0], green: parts[1], blue: parts[2]) : nil
    }

    private static func input(_ body: String, _ last: Character) -> PaneInput? {
        if body.hasPrefix("<") { return mouse(body.dropFirst().split(separator: ";").compactMap { Int($0) }, pressed: last == "M") }
        switch (last, body) {
        case ("I", ""): return .focus(true)
        case ("O", ""): return .focus(false)
        case ("n", "0"): return .ready
        case ("n", "?997;1"): return .dark(true)
        case ("n", "?997;2"): return .dark(false)
        // Asked for the mouse in pixels, it knows no such thing, or never does it.
        case ("y", "?1016;0$"), ("y", "?1016;4$"): return .cells
        case ("u", "?1"): return .keyboard
        default: break
        }
        guard !body.hasPrefix("?") else { return nil }
        let parts = body.split(separator: ";", omittingEmptySubsequences: false).map { $0.split(separator: ":").first.flatMap { Int($0) } }
        let code = parts.first.flatMap { $0 } ?? 1
        if last == "t" {
            guard code == 6, parts.count == 3, let height = parts[1], let width = parts[2], height > 0, width > 0 else { return nil }
            return .cell(width: width, height: height)
        }
        // One more than the sum of what is held. Caps Lock and Num Lock change nothing here.
        let held = (parts.count > 1 ? parts[1] ?? 1 : 1) - 1
        var name: String?
        switch last {
        case "A": name = "up"
        case "B": name = "down"
        case "C": name = "right"
        case "D": name = "left"
        case "H": name = "home"
        case "F": name = "end"
        case "~": name = [1: "home", 3: "delete", 4: "end", 5: "pageup", 6: "pagedown", 7: "home", 8: "end"][code]
        case "u":
            name = [13: "enter", 57414: "enter", 9: "tab", 127: "backspace", 27: "escape"][code]
            if name == nil, let scalar = UnicodeScalar(code), !(57344...63743).contains(code) { name = String(scalar) }
        default: break
        }
        guard let name else { return nil }
        // VS Code 1.110 sends the space this way, and others do with ⇧.
        if name == " ", held & ~1 == 0 { return .text(name) }
        let modifiers = [(4, "ctrl+"), (2, "alt+"), (1, "shift+"), (8, "cmd+")].filter { held & $0.0 != 0 }.map(\.1).joined()
        return .key(modifiers + name)
    }

    private static func mouse(_ numbers: [Int], pressed: Bool) -> PaneInput? {
        guard numbers.count == 3 else { return nil }
        let button = numbers[0], x = numbers[1] - 1, y = numbers[2] - 1
        if button & 64 != 0 { return button & 3 == 0 ? .wheel(-1) : button & 3 == 1 ? .wheel(1) : nil }
        guard button & 3 == 0 else { return nil }
        return .mouse(!pressed ? .up : button & 32 != 0 ? .drag : .down, x: x, y: y, shift: button & 4 != 0, held: button & 24 != 0)
    }
}
