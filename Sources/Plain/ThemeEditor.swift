import AppKit
import PlainKit
import SwiftUI

/// The window of New Theme…, which starts from the theme that is on, and of Edit…, on one of yours. Nothing is written
/// before Save. One window for each theme.
@MainActor
final class ThemeEditor: NSObject, NSWindowDelegate {
    private(set) static var open: [ThemeEditor] = []
    /// Nil for a new theme.
    let id: String?
    let draft: ThemeDraft
    let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: true)

    static func show(editing id: String? = nil) {
        do {
            let editor = try open.first { $0.id == id } ?? ThemeEditor(id)
            NSApp.activate()
            editor.window.makeKeyAndOrderFront(nil)
        } catch {
            ThemeDialog.say("This theme can’t be edited", error)
        }
    }

    private init(_ id: String?) throws {
        self.id = id
        draft = try id.map { try ThemeDraft(editing: $0) } ?? ThemeDraft(from: Looks.theme)
        super.init()
        window.title = id == nil ? "New Theme" : "Edit Theme"
        let page = ThemeEditorPage(title: window.title, draft: draft, startsDark: Theme.isDark(NSApp.effectiveAppearance), cancel: { [weak self] in self?.window.close() },
                                   save: { [weak self] in self?.save() })
        // The page has the title, in the middle of the row: macOS puts it at the left.
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.delegate = self
        let host = NSHostingController(rootView: page)
        host.safeAreaRegions = []
        window.show(host)
        Self.open.append(self)
    }

    /// A name that is taken gets a number: no other theme is written over from here.
    private func save() {
        do {
            let own = Looks.own, name = own.free(draft.fileName, for: id)
            // The theme that is on is not picked again: a font you picked over its own stays, unless its own was changed here.
            let isOn = id != nil && id == Looks.theme && draft.font == Theme.theme?.font
            let saved = try own.save(draft.data(named: name), named: name, over: id)
            window.close()
            Looks.take(saved, picked: !isOn)
        } catch {
            ThemeDialog.say("\(draft.fileName) can’t be saved", error)
        }
    }

    func windowWillClose(_ notification: Notification) {
        Self.open.removeAll { $0 === self }
        // The Mac's panel of colours was for this window.
        if NSColorPanel.sharedColorPanelExists { NSColorPanel.shared.close() }
    }
}

struct ThemeEditorPage: View {
    let title: String
    @Bindable var draft: ThemeDraft
    @State private var isDark: Bool
    @State private var showsFonts = false
    @FocusState private var isNaming: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.appearsActive) private var isActive
    let cancel: () -> Void
    let save: () -> Void

    init(title: String, draft: ThemeDraft, startsDark: Bool, cancel: @escaping () -> Void, save: @escaping () -> Void) {
        (self.title, self.draft, self.cancel, self.save) = (title, draft, cancel, save)
        _isDark = State(initialValue: startsDark)
    }

    var body: some View {
        VStack(spacing: 20) {
            Text(title).font(.headline).foregroundStyle(isActive ? .primary : .tertiary).frame(height: 32).padding(.bottom, -4).accessibilityHidden(true)
            HStack(alignment: .top, spacing: 20) {
                VStack(spacing: 20) {
                    ThemeBox(rows: 3) { row in
                        switch row {
                        case 0: field("Name", $draft.name, ThemeFile.longestName, prompt: nil).focused($isNaming)
                        case 1: field("Made by", $draft.author, ThemeFile.longestAuthor, prompt: "Optional")
                        default:
                            Text("Font")
                            Spacer()
                            PopUpButton(name: "Font", value: draft.font ?? "None", isOpen: $showsFonts) {
                                FontMenu(chosen: Fonts.face(named: draft.font), offersNone: true) { draft.font = $0?.name }
                            }
                        }
                    }
                    colors([("Page", "page"), ("Cards", "panel"), ("Text", "text"), ("Quiet text", "muted"), ("Links", "accent")])
                    colors([("Your notes", "note"), ("Added", "added"), ("Removed", "removed")])
                }
                .frame(width: 310)
                VStack(spacing: 12) {
                    Picker("Side", selection: $isDark) {
                        Text("Light").tag(false)
                        Text("Dark").tag(true)
                    }
                    .pickerStyle(.segmented).buttonSizing(.flexible).labelsHidden().frame(width: 180)
                    // Gray, not the Mac's blue: only Save is.
                    .tint(Color(white: scheme == .dark ? 0.4 : 1))
                    ThemeSample(name: draft.fileName.isEmpty ? "New Theme" : draft.fileName, side: draft.side(dark: isDark),
                                face: Fonts.face(named: draft.font) ?? Fonts.choice.yours, isLarge: true)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5) }
                }
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Save", action: save).keyboardShortcut(.defaultAction).disabled(draft.fileName.isEmpty)
            }
        }
        .padding([.horizontal, .bottom], 20)
        .frame(width: 740)
        .onAppear { isNaming = true }
    }

    private func field(_ name: String, _ text: Binding<String>, _ longest: Int, prompt: String?) -> some View {
        HStack {
            Text(name)
            Spacer()
            TextField(name, text: text, prompt: prompt.map { Text($0) }).labelsHidden().textFieldStyle(.roundedBorder).frame(width: 190)
                .accessibilityLabel(name)
                // What a file can hold: one line, and no longer.
                .onChange(of: text.wrappedValue) { text.wrappedValue = ThemeFile.plain(text.wrappedValue, longest: longest) }
        }
    }

    private func colors(_ roles: [(name: String, role: String)]) -> some View {
        ThemeBox(rows: roles.count) { row in
            let (name, role) = roles[row]
            let color = Binding { draft.color(role, dark: isDark) } set: { draft.set(role, dark: isDark, to: $0) }
            Text(name)
            Spacer()
            // Each side has its own field: what is half typed in one is not taken for the other's.
            ThemeCode(name: name, color: color).id(isDark)
            ColorPicker(name, selection: Binding { Color(color.wrappedValue) } set: { new in
                if let new = ThemeFile.Color(NSColor(new)) { color.wrappedValue = new }
            }, supportsOpacity: false).labelsHidden()
        }
    }
}

/// A group of rows, as Settings has them.
private struct ThemeBox<Row: View>: View {
    let rows: Int
    @ViewBuilder let row: (Int) -> Row

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<rows, id: \.self) { at in
                if at > 0 { Divider() }
                HStack(spacing: 0) { row(at) }.frame(height: 36)
            }
        }
        .padding(.horizontal, 10)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// The code of a colour, `#0B6E8A`, to type or paste over, with or without the #. It is taken as soon as it is whole.
/// What is no code is put back when the field is left.
private struct ThemeCode: View {
    let name: String
    @Binding var color: ThemeFile.Color
    @State private var typed = ""
    @FocusState private var hasKeys: Bool

    var body: some View {
        TextField("\(name) code", text: $typed).labelsHidden().textFieldStyle(.plain)
            .font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
            .frame(width: 76)
            .accessibilityLabel("\(name) code")
            .focused($hasKeys)
            .onChange(of: color.hex, initial: true) { if code(typed)?.hex != color.hex { typed = color.hex } }
            .onChange(of: typed) { if let code = code(typed) { color = code } }
            .onChange(of: hasKeys) { if !hasKeys { typed = color.hex } }
            // Return is for the code here. Anywhere else it saves.
            .onKeyPress(.return) {
                typed = color.hex
                return .handled
            }
    }

    private func code(_ text: String) -> ThemeFile.Color? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return ThemeFile.Color(text.hasPrefix("#") ? text : "#" + text)
    }
}
