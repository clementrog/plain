import CryptoKit
import Darwin
import Foundation
import Security

struct DoorError: LocalizedError, Equatable {
    let status: Int
    let message: String
    var errorDescription: String? { message }
}

struct PhoneDoor: Sendable {
    static let maxBody = 5_000_000
    static let port: UInt16 = 7492
    /// Where the bridge listens; Tailscale Serve answers on `port` and proxies here. Two ports, because Serve's own
    /// listeners on `port` keep a restarted bridge from binding the same number on the loopback.
    static let localPort: UInt16 = 7493
    let login: String
    let host: String
    let token: @Sendable () throws -> String?

    func authorize(method: String, path: String, headers: [String: String], bodySize: Int) throws {
        let endpoint=path.split(separator:"?",maxSplits:1).first.map(String.init) ?? path
        guard ["/v1/recents","/v1/folders","/v1/file","/v1/version","/v1/send","/v1/asset"].contains(endpoint) else { throw DoorError(status:404,message:"Not found.") }
        let allowed=endpoint == "/v1/send" ? method == "POST" : method == "GET" || (method == "PUT" && endpoint == "/v1/file")
        guard allowed else { throw DoorError(status:405,message:"Method not allowed.") }
        let requestedHost = headers["host"]?.lowercased()
        guard requestedHost == host.lowercased() || requestedHost == "\(host.lowercased()):\(Self.port)" else {
            throw DoorError(status: 403, message: "Wrong host.")
        }
        guard headers["tailscale-user-login"]?.lowercased() == login.lowercased() else {
            throw DoorError(status: 403, message: "Wrong Tailscale login.")
        }
        // A running listener must see rotation immediately. Never create a missing token here.
        guard let token = try? token() else { throw DoorError(status: 401, message: "Wrong token.") }
        // Hash both sides to compare a fixed number of bytes, even for an invalid-length token.
        let given = Array(SHA256.hash(data: Data((headers["authorization"] ?? "").utf8)))
        let expected = Array(SHA256.hash(data: Data(("Bearer " + token).utf8)))
        let matches = given.withUnsafeBytes { a in
            expected.withUnsafeBytes { b in timingsafe_bcmp(a.baseAddress!, b.baseAddress!, a.count) == 0 }
        }
        guard matches else { throw DoorError(status: 401, message: "Wrong token.") }
        guard bodySize >= 0, bodySize <= Self.maxBody else {
            throw DoorError(status: 413, message: "Request too large.")
        }
    }

    struct Identity: Sendable {
        let login: String
        let host: String

        static func parse(_ data: Data) throws -> Self {
            struct Status: Decodable {
                struct Node: Decodable { let UserID: UInt64; let DNSName: String }
                struct User: Decodable { let LoginName: String }
                let node: Node
                let users: [String: User]
                enum CodingKeys: String, CodingKey { case node = "Self", users = "User" }
            }
            let status = try JSONDecoder().decode(Status.self, from: data)
            let dns = status.node.DNSName
            let host = dns.hasSuffix(".") ? String(dns.dropLast()) : dns
            guard let login = status.users[String(status.node.UserID)]?.LoginName, !login.isEmpty, !host.isEmpty else {
                throw DoorError(status: 500, message: "Tailscale is not signed in or this Mac has no tailnet DNS name.")
            }
            return Self(login: login, host: host)
        }

        static func read() throws -> Self {
            let paths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
                .map { String($0) + "/tailscale" } + ["/Applications/Tailscale.app/Contents/MacOS/Tailscale",
                                                      "/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale"]
            guard let cli = paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
                throw DoorError(status: 500, message: "Couldn’t find the Tailscale CLI.")
            }
            let process = Process()
            process.executableURL = URL(filePath: cli)
            process.arguments = ["status", "--json"]
            // Without it, the app's binary started outside a terminal (LaunchAgent) tries to open the GUI instead.
            process.environment = ProcessInfo.processInfo.environment.merging(["TAILSCALE_BE_CLI": "1"]) { $1 }
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw DoorError(status: 500, message: "Couldn’t read Tailscale status.")
            }
            return try parse(data)
        }
    }
}

enum PairingToken {
    static let live = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/PlainBridge").appending(path: "phone-token")

    static func loadOrCreate(at url: URL = live, replace: Bool = false) throws -> String {
        if !replace, let token = try existing(at: url) { return token }
        var bytes = Data(count: 32)
        guard bytes.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }) == errSecSuccess else {
            throw DoorError(status: 500, message: "Couldn’t generate a Plain token.")
        }
        let token = bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        guard chmod(folder.path,0o700) == 0 else { throw POSIXError(.EACCES) }
        var template = folder.appending(path: ".phone-token.XXXXXX").path.utf8CString
        let fd = template.withUnsafeMutableBufferPointer { mkstemp($0.baseAddress!) }
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let path = template.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        defer { unlink(path) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try file.write(contentsOf: Data((token + "\n").utf8))
        try file.close()
        if replace {
            guard rename(path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } else if link(path, url.path) != 0 {
            if errno == EEXIST, let winner = try existing(at: url) { return winner }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return token
    }

    static func existing(at url: URL) throws -> String? {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              (info.st_mode & 0o777) == 0o600, info.st_size <= 44,
              let data = try file.read(upToCount: 45), let raw = String(data: data, encoding: .utf8) else {
            throw DoorError(status: 500, message: "Invalid token file. Run plain-bridge --new-token.")
        }
        let token = raw.trimmingCharacters(in: .newlines)
        guard token.range(of: #"^[A-Za-z0-9_-]{43}$"#, options: .regularExpression) != nil else {
            throw DoorError(status: 500, message: "Invalid token file. Run plain-bridge --new-token.")
        }
        return token
    }
}
