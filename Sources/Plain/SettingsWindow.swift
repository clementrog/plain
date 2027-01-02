import AppKit
import SwiftUI

/// Plain > Settings… (⌘,): one window, its tabs in the toolbar. Each tab is a form as the system draws it, as tall as
/// what it holds. One that is taller than the screen scrolls.
///
/// What it shows is read again each time the window comes to the front or another tab is chosen: an account, the default
/// app or Rex can change outside Plain. What the View menu changes shows at once, see `lookChanged`.
@MainActor
final class SettingsWindow: NSTabViewController, NSWindowDelegate {
    nonisolated static let command = "Settings…"
    private(set) static var shown: SettingsWindow?

    let general = GeneralSettings()
    let agents = AgentSettings()
    let apps = AppSettings()
    let phone = PhoneSettings()
    let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)

    static func show() {
        let settings = shown ?? SettingsWindow()
        shown = settings
        if !settings.window.isVisible { settings.clearAnswers() }
        NSApp.activate()
        settings.window.makeKeyAndOrderFront(nil)
    }

    /// View > Font > More Fonts…: General, with the menu of its Font row open.
    static func showFonts() {
        show()
        shown?.selectedTabViewItemIndex = 0
        // The row is in a window by then, which the menu opens from.
        DispatchQueue.main.async { shown?.general.showsFonts = true }
    }

    /// The font, its size, the appearance, the theme, the contents card or the notes in the margin changed, from here, a menu, a key or ⌘K.
    nonisolated static func lookChanged() { MainActor.assumeIsolated { shown?.general.readLook() } }

    private init() {
        super.init(nibName: nil, bundle: nil)
        tabStyle = .toolbar
        add("General", "gearshape", GeneralPage(settings: general))
        add("Agents", "apple.terminal", AgentsPage(settings: agents))
        add("Apps", "square.grid.2x2", AppsPage(settings: apps))
        add("iPhone", "iphone", PhonePage(settings: phone))
        window.contentViewController = self
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.delegate = self
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("not in a nib") }

    private func add(_ title: String, _ symbol: String, _ page: some View) {
        let controller = NSHostingController(rootView: page)
        controller.sizingOptions = .preferredContentSize
        controller.title = title
        let item = NSTabViewItem(viewController: controller)
        item.label = title
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        addTabViewItem(item)
    }

    // MARK: What it shows

    func windowDidBecomeKey(_ notification: Notification) { read() }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        window.title = tabViewItem?.label ?? ""
        clearAnswers()
        if window.isVisible { read() }
    }

    private func read() {
        Looks.readOwn()
        general.readLook()
        FontFamilies.shared.read()
        general.readDefaultApps()
        agents.read()
        apps.read()
        // The other Mac is asked over ssh only while its tab shows.
        if selectedTabViewItemIndex == 1 { agents.askOtherMac() }
        // Tailscale and the bridge too.
        if selectedTabViewItemIndex == 3 { phone.read() }
    }

    private func clearAnswers() {
        (general.answer, agents.answer, apps.answer, phone.answer) = (nil, nil, nil, nil)
    }

    // MARK: Its height

    /// AppKit makes the window as tall as its tab, from the top down. Near the bottom of the screen it then moves up.
    func windowDidResize(_ notification: Notification) {
        guard let screen = window.screen ?? NSScreen.main, window.frame.minY < screen.visibleFrame.minY else { return }
        window.setFrameOrigin(NSPoint(x: window.frame.minX, y: screen.visibleFrame.minY))
    }
}

// MARK: The parts of a tab

/// A tab's form. AppKit makes the window as tall as the form, so the form stops where the screen does, and scrolls.
struct SettingsForm<Sections: View>: View {
    @ViewBuilder var sections: Sections

    var body: some View {
        let screen = SettingsWindow.shown?.window.screen ?? NSScreen.main
        // The title and the tabs above it take 88.
        Form { sections }.formStyle(.grouped).frame(width: 460).frame(maxHeight: (screen?.visibleFrame.height ?? 800) - 88)
    }
}

/// A row: a picture, a name with a line under it, and its state or its button at the right.
struct SettingsRow<Picture: View, Right: View>: View {
    var name: String
    var detail: String?
    @ViewBuilder var picture: Picture
    @ViewBuilder var right: Right

    var body: some View {
        HStack(spacing: 10) {
            picture.frame(width: 26, height: 26).accessibilityHidden(true)
            SettingsWords(name: name, detail: detail)
            Spacer(minLength: 0)
            right.frame(minHeight: 24)
        }
    }
}

/// A button as the system draws a Picker's in a form. It opens a panel under it. Esc or a click elsewhere closes the panel.
struct PopUpButton<Panel: View>: View {
    var name: String
    var value: String
    @Binding var isOpen: Bool
    @ViewBuilder var panel: Panel

    var body: some View {
        Button { isOpen.toggle() } label: {
            HStack(spacing: 12) {
                Text(value).foregroundStyle(Color.primary).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 10.5, weight: .bold)).foregroundStyle(Color.primary)
                    .frame(width: 20, height: 20)
                    .background(Color.primary.opacity(0.08), in: Circle())
            }
            .padding(.trailing, 3.5)
            .frame(height: 24)
            .contentShape(Rectangle())
            .contentShape(.focusEffect, Capsule().inset(by: -3))
            // The row is as tall as the others: the button reaches over its edges.
            .padding(.vertical, -3.5)
        }
        .buttonStyle(.plain)
        .alignmentGuide(.firstTextBaseline) { $0[.firstTextBaseline] + 1 }
        .accessibilityLabel(name)
        .accessibilityValue(value)
        .popover(isPresented: $isOpen, arrowEdge: .bottom) { panel.solidPanel() }
    }
}

extension View {
    /// What a popover holds, on one solid colour, past the edges so that the arrow has it too: the panel shows nothing of
    /// what is behind it.
    func solidPanel() -> some View { background { Color(nsColor: .windowBackgroundColor).padding(-40) } }
}

/// A name, and a line under it.
struct SettingsWords: View {
    var name: String
    var detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name)
            if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
        }
    }
}

/// A state in grey, or a spinner while it is not known, then "…", with what can be done.
struct SettingsState<Items: View>: View {
    var words: String?
    /// The row's name, for VoiceOver: several rows have a "…".
    var row: String
    @ViewBuilder var items: Items

    var body: some View {
        HStack(spacing: 10) {
            if let words { Text(words).foregroundStyle(.secondary) } else { ProgressView().controlSize(.small) }
            // Borderless is the system's own button, which the keyboard and VoiceOver press. The square is drawn behind it.
            Menu { items } label: { Image(systemName: "ellipsis") }
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .menuIndicator(.hidden)
                .frame(width: 24, height: 24)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                .accessibilityLabel("More for \(row)")
        }
    }
}

/// What is under a group: what the last click answered, or what the group is for.
struct SettingsNote: View {
    var words: String
    init(_ words: String) { self.words = words }

    var body: some View {
        Text(words).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A symbol on a rounded square, where there is no app's icon to show.
struct SettingsSymbol: View {
    var name: String
    init(_ name: String) { self.name = name }

    var body: some View {
        RoundedRectangle(cornerRadius: 6).fill(Color(red: 0.54, green: 0.57, blue: 0.61))
            .overlay { Image(systemName: name).font(.system(size: 13)).foregroundStyle(.white) }
    }
}

extension DispatchQueue {
    /// Work that reads files or waits for a program, off the main thread.
    func run<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { done in async { done.resume(returning: work()) } }
    }
}
