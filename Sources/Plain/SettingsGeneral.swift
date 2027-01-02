import AppKit
import PlainKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings > General: the font, its size, light or dark, the theme, the contents card and the notes in the margin,
/// which the View menu has too, and the files Plain is this Mac's app for.
@MainActor @Observable
final class GeneralSettings {
    private(set) var face = Theme.face
    /// The menu of the Font row is open.
    var showsFonts = false
    private(set) var size = Theme.fontSize
    private(set) var appearance = Looks.appearance
    private(set) var theme = Looks.theme
    private(set) var themes = Looks.themes
    private(set) var showsContents = PlainEditorView.showsContents
    private(set) var showsNotes = Notes.marginShown
    private(set) var plainOpens: Set<DefaultApp> = []
    private(set) var changing: Set<DefaultApp> = []
    var answer: String?

    func readLook() {
        face = Theme.face
        size = Theme.fontSize
        appearance = Looks.appearance
        theme = Looks.theme
        themes = Looks.themes
        showsContents = PlainEditorView.showsContents
        showsNotes = Notes.marginShown
    }

    func readDefaultApps() { plainOpens = Set(DefaultApp.allCases.filter(\.isPlain)) }

    func usePlain(for files: DefaultApp) {
        guard changing.insert(files).inserted else { return }
        answer = nil
        Task {
            do {
                try await files.usePlain()
            } catch let error as NSError where error.underlyingErrors.contains(where: { ($0 as NSError).code == userCanceledErr }) {
                // macOS asked, and the person kept the other app.
            } catch {
                answer = "macOS did not change the app for \(files.name): \(error.localizedDescription)"
            }
            changing.remove(files)
            readDefaultApps()
        }
    }
}

/// The files Plain can be this Mac's app for.
enum DefaultApp: String, CaseIterable, Identifiable {
    case md, yml
    var id: Self { self }
    var name: String { self == .md ? "Markdown files" : "YAML files" }
    /// The type macOS gives such a file, whichever app named it.
    private var type: UTType { UTType(filenameExtension: rawValue) ?? .plainText }

    var isPlain: Bool {
        guard let app = NSWorkspace.shared.urlForApplication(toOpen: type) else { return false }
        return Bundle(url: app)?.bundleIdentifier == Bundle.main.bundleIdentifier
    }

    func usePlain() async throws { try await Self.set(type) }

    /// macOS's own call: it asks the person, and waits. The checks put theirs in its place.
    nonisolated(unsafe) static var set: (UTType) async throws -> Void = { type in
        try await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpen: type)
    }
}

struct GeneralPage: View {
    @Bindable var settings: GeneralSettings

    var body: some View {
        SettingsForm {
            Section("Text") {
                LabeledContent("Font") {
                    PopUpButton(name: "Font", value: settings.face.name, isOpen: $settings.showsFonts) {
                        FontMenu(chosen: settings.face) { $0.map(Fonts.choose) }
                    }
                }
                LabeledContent("Size") {
                    HStack {
                        Text("\(Int(settings.size)) pt").foregroundStyle(Color.primary)
                        Stepper("Size", onIncrement: step(1), onDecrement: step(-1)).labelsHidden()
                            .accessibilityValue("\(Int(settings.size)) pt")
                    }
                }
            }
            Section("Colors") {
                Picker("Appearance", selection: Binding { settings.appearance } set: { Looks.choose($0) }) {
                    ForEach(Looks.Appearance.allCases, id: \.self) { Text($0.title) }
                }
                ThemeRow(themes: settings.themes, chosen: settings.theme)
            }
            Section("In every window") {
                Toggle(isOn: Binding { settings.showsContents } set: { _ in PlainEditorView.toggleContents() }) {
                    SettingsWords(name: "Show contents", detail: "The file's headings, in a card at the top right")
                        // The switch goes beside the middle of the two lines, not beside the first.
                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4.5 }
                }
                Toggle("Show notes in the margin", isOn: Binding { settings.showsNotes } set: { _ in Notes.toggleMargin() })
            }
            Section {
                ForEach(DefaultApp.allCases) { files in
                    LabeledContent(files.name) { Group {
                        if settings.changing.contains(files) {
                            ProgressView().controlSize(.small)
                        } else if settings.plainOpens.contains(files) {
                            Text("Plain")
                        } else {
                            Button("Use Plain") { settings.usePlain(for: files) }.accessibilityLabel("Use Plain for \(files.name)")
                        }
                    }.frame(minHeight: 24) }
                }
            } header: {
                Text("Default app")
            } footer: {
                SettingsNote(settings.answer ?? "To go back, choose another app in Finder, under Get Info.")
            }
        }
    }

    /// One size up or down, nil at that end.
    private func step(_ way: Int) -> (() -> Void)? {
        Fonts.size(way).map { size in { Fonts.resize(to: size) } }
    }
}
