import AppKit
import PlainKit
import SwiftUI

/// What can be done with one of your themes, and where more are.
@MainActor
enum YourTheme {
    static let website = URL(string: "https://plainmac.com/themes")!

    /// The Mac's own menu of what can take a file. Replaced in the self-test.
    static var share: (URL, NSView) -> Void = { file, view in
        NSSharingServicePicker(items: [file]).show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }

    /// The form that sends a theme in, filled in, in the browser. Nothing is sent from here.
    static func submission(of theme: ThemeFile, _ data: Data) -> URL {
        func encoded(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }
        return URL(string: "https://github.com/\(About.feedbackRepository)/issues/new?template=theme.yml"
            + "&title=\(encoded("Theme: " + theme.name))&theme=\(encoded(String(decoding: data, as: UTF8.self)))")!
    }

    static func submit(_ id: String) {
        do {
            let data = try ThemeFile.data(at: Looks.url(of: id))
            LinkOpener.openExternally(submission(of: try ThemeFile(data), data))
        } catch {
            ThemeDialog.say("This theme can’t be sent", error)
        }
    }

    /// To the Trash. Plain's own colours are back, as it was on.
    static func delete(_ id: String, named name: String) {
        do { try Looks.own.delete(id) } catch { ThemeDialog.say("\(name) can’t be deleted", error) }
        Looks.readOwn()
    }
}

/// The "…" beside one of your themes, in the Theme row of Settings.
struct ThemeMore: View {
    let id: String
    let theme: ThemeFile
    @State private var isOpen = false
    @State private var anchor = Anchor()

    var body: some View {
        Button { isOpen.toggle() } label: {
            Image(systemName: "ellipsis").foregroundStyle(Color.primary)
                .frame(width: 24, height: 24)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(RoundedRectangle(cornerRadius: 6))
                .contentShape(.focusEffect, RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .background { anchor }
        .accessibilityLabel("More for \(theme.name)")
        .popover(isPresented: $isOpen, arrowEdge: .bottom) { menu.solidPanel() }
    }

    private var menu: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                ThemePicture(theme: theme).frame(width: 68, height: 46)
                Text(theme.name).font(.system(size: 13, weight: .semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 12)
            .accessibilityElement(children: .combine)
            Divider().padding(.horizontal, 16)
            VStack(spacing: 0) {
                item("Edit…", "square.and.pencil") { ThemeEditor.show(editing: id) }
                item("Share…", "square.and.arrow.up") { YourTheme.share(Looks.url(of: id), anchor.view) }
                item("Submit to plainmac.com…", "globe") { YourTheme.submit(id) }
                item("Show in Finder", "folder") { LinkOpener.showInFinder(Looks.url(of: id)) }
            }
            .padding(6)
            Divider().padding(.horizontal, 16)
            item("Delete", "trash") { YourTheme.delete(id, named: theme.name) }.padding(6)
        }
        // The row it opens from has lighter words of its own.
        .foregroundStyle(Color.primary)
        .multilineTextAlignment(.leading)
        .frame(width: 240)
    }

    private func item(_ name: String, _ symbol: String, _ act: @escaping () -> Void) -> some View {
        ThemeMenuItem(name: name, symbol: symbol) {
            isOpen = false
            // Once the menu is gone: a window it opens, or the share menu, comes in front.
            DispatchQueue.main.async(execute: act)
        }
    }

    /// The place of the button in the window, which the share menu opens from.
    private struct Anchor: NSViewRepresentable {
        let view = NSView()
        func makeNSView(context: Context) -> NSView { view }
        func updateNSView(_ view: NSView, context: Context) {}
    }
}

private struct ThemeMenuItem: View {
    let name: String
    let symbol: String
    let act: () -> Void
    @State private var isUnderPointer = false

    var body: some View {
        Button(action: act) {
            HStack(spacing: 10) {
                Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 16, height: 16)
                Text(name)
                Spacer(minLength: 0)
            }
            .font(.system(size: 13))
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background { if isUnderPointer { RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.06)) } }
            .contentShape(Rectangle())
            .contentShape(.focusEffect, RoundedRectangle(cornerRadius: 12).inset(by: 2))
        }
        .buttonStyle(.plain)
        .onHover { isUnderPointer = $0 }
        .accessibilityLabel(name)
    }
}
