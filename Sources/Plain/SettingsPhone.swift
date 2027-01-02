import AppKit
import CoreImage
import SwiftUI

/// Settings > iPhone: this Mac's files open on the iPhone, or not, the code that pairs it, and the folders it can open.
/// What stands behind it is in PhoneBridge.swift.
@MainActor @Observable
final class PhoneSettings {
    /// Nil until it is read.
    private(set) var state: PhoneBridge.State?
    /// The state's code, drawn.
    private(set) var picture: NSImage?
    /// What the switch was just put on, while that is done.
    private(set) var turning: Bool?
    var answer: PhoneBridge.Answer?

    var showsText = false
    var asksForNewCode = false

    func read() {
        Task { show(await PhoneBridge.queue.run(PhoneBridge.read)) }
    }

    private func show(_ new: PhoneBridge.State) {
        if new.code != state?.code { picture = new.code.flatMap(Self.draw) }
        state = new
        if new.code == nil { (showsText, asksForNewCode) = (false, false) }
    }

    func turn(_ on: Bool) {
        guard turning == nil else { return }
        turning = on
        change(on ? PhoneBridge.turnOn : PhoneBridge.turnOff)
    }

    func change(_ change: @escaping () -> PhoneBridge.Answer?) {
        answer = nil
        Task {
            let (said, now) = await PhoneBridge.queue.run { (change(), PhoneBridge.read()) }
            turning = nil
            show(now)
            answer = said
        }
    }

    func addFolder() {
        guard let window = SettingsWindow.shown?.window else { return }
        let panel = NSOpenPanel()
        (panel.canChooseDirectories, panel.canChooseFiles) = (true, false)
        panel.prompt = "Add"
        panel.message = "Your iPhone can open the Markdown and YAML files in this folder."
        panel.beginSheetModal(for: window) { answer in
            guard answer == .OK, let folder = panel.url else { return }
            self.change { PhoneBridge.add(folder) }
        }
    }

    private static func draw(_ code: String) -> NSImage? {
        // A screen does not get dirty: the lowest correction gives the largest squares, for a camera.
        guard let filter = CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data(code.utf8), "inputCorrectionLevel": "L"]),
              let image = filter.outputImage, let drawn = CIContext().createCGImage(image, from: image.extent) else { return nil }
        return NSImage(cgImage: drawn, size: image.extent.size)
    }
}

struct PhonePage: View {
    @Bindable var settings: PhoneSettings

    var body: some View {
        let state = settings.state
        let isOn = settings.turning ?? state?.isOn ?? false
        SettingsForm {
            Section {
                Toggle(isOn: Binding { isOn } set: { settings.turn($0) }) {
                    HStack {
                        Text("Open this Mac's files on your iPhone")
                        if settings.turning != nil || state == nil { ProgressView().controlSize(.small).frame(height: 0) }
                    }
                }
                .disabled(settings.turning != nil || !canTurn)
                if let state, PhoneBridge.refusal == nil { TailscaleRow(state: state.tailscale) }
                if let trouble = state?.trouble { SettingsWords(name: "Not reachable from your iPhone", detail: trouble) }
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    SettingsNote(PhoneBridge.refusal ?? settings.answer?.words ?? (state?.portIsLeft == true ? PhoneBridge.portWords : nil)
                        ?? "Needs Tailscale on this Mac and your iPhone, signed in to the same account.")
                    if let page = settings.answer?.page { Button("Open Tailscale's Page…") { NSWorkspace.shared.open(page) } }
                }
            }
            if let state, state.isOn, settings.turning == nil {
                if state.code != nil { Section { code } }
                Section("Folders your iPhone can open") {
                    ForEach(state.folders) { folder in
                        LabeledContent {
                            SettingsState(words: folder.isThere ? "" : "Not found", row: folder.name) {
                                Button("Remove") { settings.change { PhoneBridge.remove(folder.name) } }
                            }
                        } label: {
                            Text(folder.name).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    Button("Add Folder…") { settings.addFolder() }.frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
        .sheet(isPresented: $settings.showsText) { CodeSheet(code: state?.code ?? "") }
        .alert("Make a new code?", isPresented: $settings.asksForNewCode) {
            Button("New Code") { settings.change(PhoneBridge.makeNewCode) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every iPhone paired with this Mac will need to scan the new code.")
        }
    }

    /// Off goes without Tailscale. On does not.
    private var canTurn: Bool {
        guard PhoneBridge.refusal == nil, let state = settings.state else { return false }
        if case .on = state.tailscale { return true }
        return state.isOn
    }

    private var code: some View {
        HStack(spacing: 18) {
            // Black on white in the dark too: a camera reads it so.
            RoundedRectangle(cornerRadius: 6).fill(.white).frame(width: 132, height: 132).overlay {
                if let picture = settings.picture { Image(nsImage: picture).interpolation(.none).resizable().frame(width: 120, height: 120) }
            }
            .accessibilityElement().accessibilityLabel("The code to scan with your iPhone")
            VStack(alignment: .leading, spacing: 12) {
                SettingsWords(name: "Add this Mac to your iPhone",
                              detail: "In Plain on your iPhone, open Settings, then Add a Mac, and scan this code.")
                HStack {
                    Button("Show as Text…") { settings.showsText = true }
                    Button("New Code…") { settings.asksForNewCode = true }
                }
            }
        }
        .padding(.vertical, 4)
    }
}

/// What Tailscale still needs, nothing when it is ready.
private struct TailscaleRow: View {
    let state: PhoneBridge.Tailscale

    private var words: String? {
        switch state {
        case .missing: "Not on this Mac"
        case .signedOut: "Signed out"
        case .waiting: "Waits for the yes of your network's admin"
        case .off: "Off"
        case .on: nil
        }
    }

    var body: some View {
        if let words {
            HStack {
                SettingsWords(name: "Tailscale", detail: words)
                Spacer()
                if state == .missing {
                    Button("Get Tailscale…") { NSWorkspace.shared.open(URL(string: "https://tailscale.com/download/mac")!) }
                } else if let app = ["io.tailscale.ipn.macsys", "io.tailscale.ipn.macos"].lazy
                    .compactMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }).first {
                    Button("Open Tailscale…") { NSWorkspace.shared.openApplication(at: app, configuration: .init()) }
                }
            }
        }
    }
}

/// Show as Text…
private struct CodeSheet: View {
    let code: String
    @Environment(\.dismiss) private var dismiss
    @State private var isCopied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("The code, as text").font(.headline)
            Text(code).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            SettingsNote("Copy it here and paste it on your iPhone. Anyone signed in to your Tailscale account who has it can open these files.")
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isCopied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    isCopied = NSPasteboard.general.setString(code, forType: .string)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}
