import AppKit
import PlainKit

/// About Plain names the build, and Help > Send Feedback… opens an issue about it.
extension SelfTest {
    /// Chooses a menu item the way a click on it does: the menu validates it, then sends its action.
    func choose(_ title: String, in menuTitle: String) async -> Bool {
        guard let menu = NSApp.mainMenu?.items.first(where: { $0.submenu?.title == menuTitle })?.submenu,
              let index = menu.items.firstIndex(where: { $0.title == title }) else { return false }
        menu.update()
        guard menu.items[index].isEnabled else { return false }
        menu.performActionForItem(at: index)
        await drain()
        return true
    }

    func testAbout() async {
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        check("about: Plain > About Plain can be chosen", await choose("About Plain", in: "Plain"))
        var panel: NSWindow?
        await until(2) {
            panel = NSApp.windows.first { !before.contains(ObjectIdentifier($0)) && $0.isVisible }
            return panel != nil
        }
        let labels = panel?.contentView.map(texts(in:)) ?? []
        print("NOTE  About Plain: \(labels.filter { $0.count < 80 })")
        let commit = (Bundle.main.infoDictionary?["PlainBuildCommit"] as? String)?.prefix(7) ?? "none"
        check("about: it shows the version and the commit Plain was built from",
              About.build.hasPrefix(commit) && labels.contains { $0.contains(About.version) && $0.contains(About.build) },
              "build \(About.build), labels \(labels.filter { $0.count < 80 })")
        check("about: it holds the licenses of swift-markdown and cmark",
              labels.contains { $0.contains("swift-markdown") && $0.contains("Apache License") && $0.contains("John MacFarlane") })
        panel?.close()

        // Help > Send Feedback…: one new issue in the public repository handed to the system, nothing opened here.
        var opened: [URL] = []
        let openExternally = LinkOpener.openExternally
        LinkOpener.openExternally = { opened.append($0) }
        let chosen = await choose("Send Feedback…", in: "Help")
        LinkOpener.openExternally = openExternally
        let parts = opened.first.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        let field = { (name: String) in parts?.queryItems?.first { $0.name == name }?.value ?? "" }
        check("feedback: Help > Send Feedback… hands one new issue in \(About.feedbackRepository) to the system",
              chosen && opened.count == 1 && parts?.scheme == "https" && parts?.host == "github.com"
                && parts?.path == "/\(About.feedbackRepository)/issues/new", "\(opened)")
        check("feedback: the title names the version and the commit",
              field("title") == "Plain \(About.version) (\(About.build))", field("title"))
        let body = field("body")
        check("feedback: the body names the build, macOS and the model",
              body.contains("Plain \(About.version) (\(About.build))") && body.contains("macOS 26.") && !body.contains("unknown"),
              body)
    }
}
