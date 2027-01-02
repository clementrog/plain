import AppKit
import PlainKit
import SwiftUI
import UniformTypeIdentifiers

/// A theme someone sent: a `.plaintheme` file, or a `plainmac://theme` link, which holds the whole file. It is shown
/// first, and kept only when Add is pressed.
@MainActor
enum ThemeAdding {
    /// What is still to be asked about: one window at a time, in the order they came.
    private static var waiting: [Swift.Result<Data, Error>] = []
    private static var isAsking = false

    /// What was opened from outside Plain. False when it is no theme and no link of Plain's. Another link does nothing.
    static func takes(_ url: URL) -> Bool {
        if url.scheme?.lowercased() == "plainmac" {
            if let data = ThemeFile.data(in: url) { ask(about: .success(data)) }
            return true
        }
        guard url.isFileURL, url.pathExtension.lowercased() == "plaintheme" else { return false }
        // Read now: what a mail or a browser opens may be gone by the time it is asked about.
        ask(about: Swift.Result { try ThemeFile.data(at: url) })
        return true
    }

    /// Add from File…, over Settings. The checks put their own file in its place.
    static var chooseFile: (NSWindow, @escaping (URL) -> Void) -> Void = { window, chosen in
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "plaintheme") ?? .json]
        panel.beginSheetModal(for: window) { if $0 == .OK, let url = panel.url { chosen(url) } }
    }

    private static func ask(about file: Swift.Result<Data, Error>) {
        waiting.append(file)
        if !isAsking { next() }
    }

    private static func next() {
        isAsking = !waiting.isEmpty
        guard isAsking else { return }
        do {
            let arrival = try Looks.own.arrival(waiting.removeFirst().get())
            let title = arrival.replaces == nil ? "Add the theme \(arrival.theme.name)?" : "Replace your theme \(arrival.theme.name)?"
            ThemeDialog.show(title, closed: { next() }) { close in
                AddTheme(title: title, theme: arrival.theme, verb: arrival.replaces == nil ? "Add" : "Replace", cancel: close) {
                    close()
                    do { Looks.take(try Looks.own.add(arrival)) } catch { ThemeDialog.say("\(arrival.theme.name) can’t be added", error) }
                }
            }
        } catch {
            ThemeDialog.say(((error as? ThemeFile.Problem)?.theme ?? "This theme") + " can’t be added", error, closed: { next() })
        }
    }
}

extension NSWindow {
    /// What SwiftUI draws, at its own size, in the middle of the screen.
    func show(_ host: NSHostingController<some View>) {
        // The window keeps its own title row: SwiftUI would give it one with a toolbar, and a line under it.
        host.sceneBridgingOptions = []
        host.sizingOptions = [.preferredContentSize, .intrinsicContentSize]
        contentViewController = host
        setContentSize(host.view.fittingSize)
        center()
    }
}

/// A small window in the middle of the screen, without a title row, as macOS's own alerts. An alert would stop the
/// rest of Plain while it waits.
@MainActor
final class ThemeDialog: NSObject, NSWindowDelegate {
    private(set) static var shown: [ThemeDialog] = []
    let window = NSWindow(contentRect: .zero, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: true)
    private let closed: @MainActor @Sendable () -> Void

    static func show(_ title: String, closed: @escaping @MainActor @Sendable () -> Void = {}, @ViewBuilder _ content: (_ close: @escaping () -> Void) -> some View) {
        let dialog = ThemeDialog(title, closed)
        shown.append(dialog)
        let host = NSHostingController(rootView: content { [weak dialog] in dialog?.window.close() })
        // It has no title row to keep clear of.
        host.safeAreaRegions = []
        dialog.window.show(host)
        NSApp.activate()
        dialog.window.makeKeyAndOrderFront(nil)
    }

    /// What went wrong, and OK.
    static func say(_ title: String, _ error: Error, closed: @escaping @MainActor @Sendable () -> Void = {}) {
        let sentence = (error as? ThemeFile.Problem)?.description ?? error.localizedDescription
        show(title, closed: closed) { ThemeProblem(title: title, sentence: sentence, close: $0) }
    }

    private init(_ title: String, _ closed: @escaping @MainActor @Sendable () -> Void) {
        self.closed = closed
        super.init()
        window.title = title
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.tabbingMode = .disallowed
        window.delegate = self
    }

    func windowWillClose(_ notification: Notification) {
        Self.shown.removeAll { $0 === self }
        // Once this one is gone: the next takes the keys.
        DispatchQueue.main.async(execute: closed)
    }
}

/// "Add the theme Seaside?", with its two sides.
private struct AddTheme: View {
    let title: String
    let theme: ThemeFile
    let verb: String
    let cancel: () -> Void
    let add: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            DialogWords(title: title, sentence: theme.author.map { "Made by \($0)" })
            HStack(spacing: 0) {
                ForEach([false, true], id: \.self) { dark in
                    ThemeSample(name: theme.name, side: theme.side(dark: dark) ?? .plain(dark: dark), face: Fonts.face(named: theme.font) ?? Fonts.choice.yours)
                        .frame(width: 245)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5) }
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button(verb, action: add).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 530)
    }
}

private struct ThemeProblem: View {
    let title: String
    let sentence: String
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            DialogWords(title: title, sentence: sentence)
            HStack {
                // Esc closes it too: it has one button, for both.
                Button("", action: close).keyboardShortcut(.cancelAction).opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
                Spacer()
                Button("OK", action: close).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 320)
    }
}

private struct DialogWords: View {
    let title: String
    let sentence: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 13, weight: .semibold))
            if let sentence { Text(sentence).font(.system(size: 11)).foregroundStyle(.secondary) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
