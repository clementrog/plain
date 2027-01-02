import Foundation

/// The code a Mac shows in Plain's Settings, under iPhone, as a picture to scan or as text:
/// `plain://pair?v=1&name=<the Mac's name>&host=<its tailnet name>&port=7492&token=<token>`.
struct PairingCode: Sendable {
    let name:String
    let host:String
    let port:Int
    let token:String
    /// Nil for anything else, a code of a later kind included.
    init?(_ text:String) {
        guard let code=URLComponents(string:text.trimmingCharacters(in:.whitespacesAndNewlines)),
              code.scheme?.lowercased() == "plain",code.host?.lowercased() == "pair" else { return nil }
        func value(_ name:String) -> String? { code.queryItems?.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : $0 } }
        guard value("v") == "1",let name=value("name"),let host=value("host"),let token=value("token"),
              let port=value("port").flatMap({ Int($0) }),(1...65535).contains(port),
              // A machine's name and nothing more: the address is made from it.
              host.utf8.allSatisfy({ $0 == 45 || $0 == 46 || (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }) else { return nil }
        self.name=name;self.host=host;self.port=port;self.token=token
    }
    var address:String {
        #if DEBUG || PLAIN_TESTING
        if host == "127.0.0.1",ProcessInfo.processInfo.environment["PLAIN_LOOPBACK_TEST_LOGIN"] != nil { return "http://\(host):\(port)" }
        #endif
        return "https://\(host):\(port)"
    }
}

/// What a Mac answered when Settings asked it.
enum MacState: Equatable, Sendable {
    /// With the folders it opens to this iPhone. Nil from a Mac whose Plain is too old to say.
    case connected(folders:[String]?)
    case unreachable
    case needsNewCode
    var words:String {
        switch self { case .connected:return "Connected";case .unreachable:return "Not reachable";case .needsNewCode:return "Needs the new code" }
    }
}

/// Why a code added no Mac. Nothing of it is kept.
enum PairingFailure: Equatable {
    case notPlain
    /// The Mac has made a new code since.
    case oldCode(name:String)
    /// The new code was asked for one Mac, and this one is another's.
    case otherMac(wanted:String)
    case noAnswer(name:String)
    case notKept
    var title:String {
        switch self {
        case .notPlain: return "That code is not from Plain"
        case .oldCode: return "That code no longer works"
        case .otherMac: return "That code is from another Mac"
        case .noAnswer(let name): return name+" does not answer"
        case .notKept: return "This iPhone could not keep the code"
        }
    }
    var detail:String {
        switch self {
        case .notPlain: return "Use the one in Plain's Settings on your Mac, under iPhone."
        case .oldCode(let name),.otherMac(let name): return "Use the one in Plain's Settings on \(name), under iPhone."
        case .noAnswer: return Self.checkMac
        case .notKept: return "Scan it again."
        }
    }
    static let checkMac="Check that it is awake, and that Tailscale is on, there and on this iPhone."
}
