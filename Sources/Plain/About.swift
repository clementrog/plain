import AppKit
import PlainKit

/// What tells one build of Plain from another, for About Plain and Help > Send Feedback…: Plain
/// goes to someone else's Mac, and a report has to name the build it is about.
enum About {
    /// Plain's public GitHub repository. Anyone with a GitHub account can open an issue there.
    static let feedbackRepository = "clementrog/plain"

    private static var info: [String: Any] { Bundle.main.infoDictionary ?? [:] }

    static var version: String { info["CFBundleShortVersionString"] as? String ?? "?" }

    /// The commit Plain was built from, short, marked when the folder had changes not committed.
    static var build: String {
        guard let commit = info["PlainBuildCommit"] as? String else { return "commit unknown" }
        return String(commit.prefix(7)) + (info["PlainBuildDirty"] as? Bool == true ? " modified" : "")
    }

    /// macOS and the Mac's model, such as "macOS 26.5.1 (25F80), Mac15,3".
    static var mac: String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        var system = "macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        if let build = sysctl("kern.osversion") { system += " (\(build))" }
        return system + ", " + (sysctl("hw.model") ?? "model unknown")
    }

    private static func sysctl(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return nil }
        return String(cString: bytes)
    }

    /// The licenses of what Plain is built with and of the themes' colours, from Contents/Resources/Licenses.
    static var credits: NSAttributedString {
        let files = [("swift-markdown", ["swift-markdown-LICENSE.txt", "swift-markdown-NOTICE.txt"]),
                     ("cmark", ["cmark-COPYING.txt"]), ("Themes", ["themes.txt"])]
        let folder = Bundle.main.resourceURL?.appendingPathComponent("Licenses")
        var text = "Plain is built with swift-markdown and cmark, and has the colors of four themes made by others. Their licenses follow."
        for (name, names) in files {
            text += "\n\n\(name)\n\n"
            text += names.compactMap { file in
                folder.flatMap { try? String(contentsOf: $0.appendingPathComponent(file), encoding: .utf8) }
            }.joined(separator: "\n")
        }
        return NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.secondaryLabelColor,
        ])
    }

    /// `Plain --feedback`: how an agent reports a problem with Plain, with this build and this Mac
    /// filled in. It prints the command and runs nothing: the agent sends the report, Plain makes no
    /// network call.
    static func printFeedback(_ arguments: [String]) -> Int32 {
        let line = "Plain \(version) (\(build)) on \(mac)"
        print("""
            \(line)

            To report a problem with Plain to Clément, who makes it, open an issue in its public repository:

            gh issue create --repo \(feedbackRepository) --title "<the problem, in one line>" --body-file - <<'EOF'
            <What happened, and what was expected. The steps, or a small Markdown sample that shows it.>

            \(line)
            EOF

            Issues there are public. Leave out anything private: client names, file paths, and the content of the user's files unless they said yes.
            Without gh, give the user this link to open the issue with the same title and text: https://github.com/\(feedbackRepository)/issues/new
            """)
        return 0
    }

    /// A new issue in the public repository, with this build and this Mac filled in, opened in the
    /// browser. The browser sends the report.
    static var feedbackURL: URL {
        let title = "Plain \(version) (\(build))"
        let body = "\n\n\n--\nPlain \(version) (\(build))\n\(mac)\n"
        func encoded(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }
        return URL(string: "https://github.com/\(feedbackRepository)/issues/new?title=\(encoded(title))&body=\(encoded(body))")!
    }
}
