import AppKit
import PlainKit
import SwiftUI

/// Settings > Agents: each Claude Code and Codex account of this Mac, with Plain's hooks in or out (AgentHooks.swift), and
/// the other Mac (HandoffRemote.swift).
@MainActor @Observable
final class AgentSettings {
    /// Nil until they are read.
    private(set) var accounts: [AgentHooks.Account]?
    private(set) var changing: Set<URL> = []
    var answer: String?

    /// The sheet of the other Mac shows.
    var editsOtherMac = false
    private(set) var otherMac: (host: String, mac: String, rex: String)?
    /// Nil while it is asked.
    private(set) var isReachable: Bool?
    private var asking: String?

    /// One thing at a time, so that what is read last is what shows.
    let queue = DispatchQueue(label: "Settings > Agents", qos: .userInitiated)

    func read() {
        Task { accounts = await queue.run(AgentHooks.accounts) }
        readOtherMac()
    }

    func change(_ account: AgentHooks.Account, _ change: @escaping (AgentHooks.Account) -> AgentHooks.Answer) {
        guard changing.insert(account.folder).inserted else { return }
        answer = nil
        Task {
            let (said, now) = await queue.run { (change(account), AgentHooks.accounts()) }
            changing.remove(account.folder)
            accounts = now
            answer = "\(said.title). \(said.words)"
        }
    }

    // MARK: The other Mac

    private func readOtherMac() {
        let before = otherMac?.host
        otherMac = RemoteOrigin.otherMac()
        if otherMac?.host != before { isReachable = nil }
    }

    func askOtherMac() {
        readOtherMac()
        guard let host = otherMac?.host, asking != host else { return }
        asking = host
        Task {
            let reached = await DispatchQueue.global(qos: .userInitiated).run { Remote.isReachable(host) }
            if asking == host { asking = nil }
            // Another host may have been typed meanwhile.
            if otherMac?.host == host { isReachable = reached }
        }
    }

    func setOtherMac(_ new: (host: String, mac: String, rex: String)?) {
        RemoteOrigin.setOtherMac(new)
        askOtherMac()
    }
}

struct AgentsPage: View {
    @Bindable var settings: AgentSettings

    var body: some View {
        SettingsForm {
            Section {
                if let accounts = settings.accounts {
                    ForEach(accounts, id: \.folder) { AccountRow(settings: settings, account: $0) }
                    if accounts.isEmpty {
                        SettingsRow(name: "No agent found", detail: "Install Claude Code or Codex, then open Settings again.") {
                            SettingsSymbol("apple.terminal")
                        } right: {}
                    }
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                }
            } header: {
                Text("Send to Agent")
            } footer: {
                SettingsNote(settings.answer ?? "Set Up adds Plain's hook, so your edits and notes go back to the session that wrote the file. "
                    + "Sending to Claude Code also needs Rex.")
            }
            Section {
                SettingsRow(name: settings.otherMac?.mac ?? "No other Mac", detail: settings.otherMac.map { "SSH host \($0.host)" }) {
                    SettingsSymbol("laptopcomputer")
                } right: {
                    if let mac = settings.otherMac {
                        SettingsState(words: settings.isReachable.map { $0 ? "Connected" : "Not reachable" }, row: mac.mac) {
                            Button("Edit…") { settings.editsOtherMac = true }
                            Button("Remove") { settings.setOtherMac(nil) }
                        }
                    } else {
                        Button("Add…") { settings.editsOtherMac = true }.accessibilityLabel("Add another Mac…")
                    }
                }
            } header: {
                Text("Your other Mac")
            } footer: {
                SettingsNote("A file an agent wrote there goes back to that agent, over SSH.")
            }
        }
        .sheet(isPresented: $settings.editsOtherMac) { OtherMacSheet(settings: settings) }
    }
}

private struct AccountRow: View {
    let settings: AgentSettings
    let account: AgentHooks.Account

    private var folder: String { (account.folder.path as NSString).abbreviatingWithTildeInPath }

    /// The state in grey, nil for one to set up, and what goes after the folder.
    private var state: (words: String?, more: String?) {
        switch account.state {
        case .ready: ("Ready", nil)
        case .almost(let why): ("Almost ready", why)
        case .notSetUp: (nil, nil)
        case .needsRex: ("Needs Rex", nil)
        case .unreadable(let why): ("Not set up", why)
        }
    }

    var body: some View {
        let state = state
        let isChanging = settings.changing.contains(account.folder)
        SettingsRow(name: account.agent.name, detail: folder + ((isChanging ? nil : state.more).map { ": " + Self.inside($0) } ?? "")) {
            if account.agent == .claude { ClaudePicture() } else { CodexPicture() }
        } right: {
            if isChanging {
                ProgressView().controlSize(.small)
            } else if let words = state.words {
                SettingsState(words: words, row: "\(account.agent.name), \(folder)") {
                    Button("Show in Finder") {
                        let file = account.folder.appendingPathComponent(account.agent.file)
                        NSWorkspace.shared.activateFileViewerSelecting([(try? file.checkResourceIsReachable()) == true ? file : account.folder])
                    }
                    // A file Plain cannot read has nothing of Plain's it could take out.
                    if state.words != "Not set up" { Button("Remove") { settings.change(account, AgentHooks.remove) } }
                }
            } else {
                Button("Set Up") { settings.change(account, AgentHooks.add) }.accessibilityLabel("Set Up \(account.agent.name), \(folder)")
            }
        }
    }

    /// Words that start a sentence, in the middle of one. A name keeps its capital.
    private static func inside(_ words: String) -> String {
        ["Claude", "Codex", "Plain"].contains { words.hasPrefix($0) } ? words : words.prefix(1).lowercased() + words.dropFirst()
    }
}

private struct ClaudePicture: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: Clawd.orange).opacity(0.12))
            .overlay { Image(nsImage: Clawd.image(size: NSSize(width: 18, height: 18))) }
    }
}

/// A prompt, as the tabs draw it for Codex.
private struct CodexPicture: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 6).fill(Color(white: 0.11))
            .overlay {
                Path { path in
                    path.addLines([CGPoint(x: 8.5, y: 9.5), CGPoint(x: 12, y: 13), CGPoint(x: 8.5, y: 16.5)])
                    path.addLines([CGPoint(x: 13.5, y: 16.5), CGPoint(x: 18, y: 16.5)])
                }
                .stroke(.white, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
    }
}

/// Add… and Edit…: the three names of the other Mac.
private struct OtherMacSheet: View {
    let settings: AgentSettings
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var host: String
    @State private var rex: String

    init(settings: AgentSettings) {
        self.settings = settings
        let now = settings.otherMac
        _name = State(initialValue: now?.mac ?? "")
        _host = State(initialValue: now?.host ?? "")
        // Empty when it is the one the name gives: it then follows the name.
        _rex = State(initialValue: now.map { $0.rex == RemoteOrigin.rexFolder(forName: $0.mac) ? "" : $0.rex } ?? "")
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    field("Name", $name)
                    field("SSH host", $host)
                    field("Name in Rex", $rex, empty: "Same as its name")
                } header: {
                    Text("Your other Mac")
                } footer: {
                    SettingsNote("Plain needs to be on that Mac too, and SSH to work without a password.")
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }.keyboardShortcut(.defaultAction).disabled(Self.typed(name).isEmpty || Self.typed(host).isEmpty)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 380)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func field(_ name: String, _ words: Binding<String>, empty: String = "") -> some View {
        LabeledContent(name) {
            TextField(name, text: words, prompt: Text(empty)).labelsHidden().textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.leading).frame(width: 190)
        }
    }

    private static func typed(_ words: String) -> String { words.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save() {
        let (name, rex) = (Self.typed(name), Self.typed(rex))
        settings.setOtherMac((Self.typed(host), name, rex.isEmpty ? RemoteOrigin.rexFolder(forName: name) : rex))
        dismiss()
    }
}
