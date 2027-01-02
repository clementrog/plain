import AppKit
import SwiftUI

/// An app of this Mac that Plain opens inside: how to find it, and how Plain goes in and out.
struct HostApp: Identifiable {
    var name: String
    /// Where it is, nil when it is not on this Mac.
    var place: () -> URL?
    var isAdded: () -> Bool
    /// The line under its name, with Plain in it or not.
    var detail: (_ added: Bool) -> String
    var add: () -> RexPlugin.Answer
    var remove: () -> RexPlugin.Answer
    var id: String { name }

    /// See RexPlugin.swift.
    static let rex = HostApp(name: "Rex") {
        guard Rex.executable() != nil else { return nil }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.superlogical.rex") ?? URL(fileURLWithPath: "/Applications/Rex.app")
    } isAdded: {
        RexPlugin.isAdded
    } detail: { added in
        guard added else { return "Edit Markdown beside Claude or Codex" }
        // The person can give Plain another key, in its line.
        let own = (try? String(contentsOf: RexPlugin.settings, encoding: .utf8))?.contains(RexPlugin.line) == false
        return own ? "Choose Open in Plain… in Rex's palette" : "Press ⇧⌘M beside Claude or Codex"
    } add: {
        RexPlugin.add()
    } remove: {
        RexPlugin.remove()
    }

    /// See CodeApp.swift.
    static let vscode = code(.vscode), cursor = code(.cursor)
    private static func code(_ app: CodeApp) -> HostApp {
        HostApp(name: app.name) { app.place } isAdded: {
            app.isAdded
        } detail: { added in
            added ? "Press ⇧⌘P and choose “Open in Plain”" : "Edit Markdown beside your code"
        } add: {
            app.add()
        } remove: {
            app.remove()
        }
    }

    /// In every terminal, so always there. See TerminalCommand.swift.
    static let command = HostApp(name: "Terminal command") { Bundle.main.bundleURL } isAdded: {
        TerminalCommand.isAdded
    } detail: { _ in
        "Type “plain notes.md” in any split"
    } add: {
        TerminalCommand.add()
    } remove: {
        TerminalCommand.remove()
    }
}

/// Settings > Apps.
@MainActor @Observable
final class AppSettings {
    struct Row: Identifiable {
        var app: HostApp
        var icon: NSImage
        var isAdded: Bool
        var detail: String
        var id: String { app.id }
    }

    private(set) var rows: [Row] = []
    private(set) var command: Row?
    private(set) var changing: Set<String> = []
    var answer: String?
    /// The row it is about: it is said under that one's group.
    private(set) var answered: String?

    /// It starts `rex`, or an editor's own tool, or a shell, which can take seconds.
    let queue = DispatchQueue(label: "Settings > Apps", qos: .userInitiated)

    func read() {
        rows = [HostApp.rex, .vscode, .cursor].compactMap(row)
        command = row(.command)
    }

    private func row(_ app: HostApp) -> Row? {
        guard let place = app.place() else { return nil }
        let added = app.isAdded()
        return Row(app: app, icon: NSWorkspace.shared.icon(forFile: place.path), isAdded: added, detail: app.detail(added))
    }

    func change(_ app: HostApp, _ change: @escaping () -> RexPlugin.Answer) {
        guard changing.insert(app.id).inserted else { return }
        answer = nil
        Task {
            let said = await queue.run(change)
            changing.remove(app.id)
            read()
            answered = app.id
            answer = "\(said.title). \(said.words)"
        }
    }
}

struct AppsPage: View {
    let settings: AppSettings

    var body: some View {
        SettingsForm {
            Section {
                ForEach(settings.rows) { row in
                    SettingsRow(name: row.app.name, detail: row.detail) {
                        // An app's icon has air around it.
                        Image(nsImage: row.icon).resizable().padding(-2.5)
                    } right: {
                        state(row, add: "Add Plain to \(row.app.name)")
                    }
                }
                if settings.rows.isEmpty {
                    SettingsRow(name: "No app found", detail: "Plain can open inside Rex, VS Code and Cursor.") { SettingsSymbol("square.grid.2x2") } right: {}
                }
            } header: {
                Text("Open Plain inside")
            } footer: {
                SettingsNote(answer(inTerminal: false) ?? "Plain lists the apps it finds on this Mac.")
            }
            Section {
                if let row = settings.command {
                    HStack(spacing: 10) {
                        SettingsWords(name: row.app.name, detail: row.detail)
                        Spacer(minLength: 0)
                        state(row, add: "Add the terminal command").frame(minHeight: 24)
                    }
                }
            } header: {
                Text("In a terminal")
            } footer: {
                SettingsNote(answer(inTerminal: true) ?? "In Ghostty, iTerm2 and others that can show pictures, the file opens in that split. Elsewhere it opens in Plain's window.")
            }
        }
    }

    private func answer(inTerminal: Bool) -> String? {
        (settings.answered == HostApp.command.id) == inTerminal ? settings.answer : nil
    }

    @ViewBuilder private func state(_ row: AppSettings.Row, add: String) -> some View {
        if settings.changing.contains(row.id) {
            ProgressView().controlSize(.small)
        } else if row.isAdded {
            SettingsState(words: "Added", row: row.app.name) {
                Button("Remove") { settings.change(row.app, row.app.remove) }
            }
        } else {
            Button("Add") { settings.change(row.app, row.app.add) }.accessibilityLabel(add)
        }
    }
}
