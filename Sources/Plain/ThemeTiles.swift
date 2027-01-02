import AppKit
import PlainKit
import SwiftUI

/// The Theme row of Settings > General. A click opens the tiles under it. They stay open while themes are tried. With
/// one of yours on, "…" has what can be done with it.
struct ThemeRow: View {
    let themes: [Looks.Listed]
    let chosen: String
    @State private var isOpen = false

    var body: some View {
        let theme = themes.first { $0.id == chosen }
        LabeledContent("Theme") {
            HStack(spacing: 10) {
                PopUpButton(name: "Theme", value: theme?.name ?? "Plain", isOpen: $isOpen) { ThemeTiles(themes: themes, chosen: chosen) }
                if OwnThemes.holds(chosen), let file = theme?.file { ThemeMore(id: chosen, theme: file).padding(.vertical, -3.5) }
            }
        }
    }
}

/// One tile per theme, its light half and its dark half, yours last. A click, or an arrow key, applies the theme at
/// once. Under them, how to have one more.
struct ThemeTiles: View {
    let themes: [Looks.Listed]
    let chosen: String
    @FocusState private var hasKeys: Bool
    @Environment(\.dismiss) private var dismiss
    private static let columns = 4, tallest: CGFloat = 4.5 * 93

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { list in
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(82), spacing: 12), count: Self.columns), spacing: 14) {
                        ForEach(themes, id: \.id) { tile($0) }
                    }
                    .padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 16)
                }
                .scrollBounceBehavior(.basedOnSize)
                // The half row at the bottom says there is more. A scroll bar would push the tiles aside.
                .scrollIndicators(.never)
                // The tiles' own height, to where they scroll.
                .frame(height: min(Self.tallest, CGFloat((themes.count + Self.columns - 1) / Self.columns) * 93 + 20))
                .onAppear { list.scrollTo(chosen, anchor: .center) }
                .onChange(of: chosen) { list.scrollTo(chosen) }
            }
            .focusable()
            .focusEffectDisabled()
            .focused($hasKeys)
            .onAppear { hasKeys = true }
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
                move([.leftArrow: -1, .rightArrow: 1, .upArrow: -Self.columns, .downArrow: Self.columns][press.key] ?? 0)
                return .handled
            }
            Divider().padding(.horizontal, 16)
            HStack(spacing: 0) {
                Button("New Theme…") { leave { ThemeEditor.show() } }
                Spacer(minLength: 0)
                Button("Add from File…") {
                    leave { if let settings = SettingsWindow.shown?.window { ThemeAdding.chooseFile(settings) { _ = ThemeAdding.takes($0) } } }
                }
                Spacer(minLength: 0)
                Button("Browse Themes") { leave { LinkOpener.openExternally(YourTheme.website) } }
            }
            .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 14)
        }
        .frame(width: 396)
    }

    private func tile(_ theme: Looks.Listed) -> some View {
        let isChosen = theme.id == chosen
        return Button { Looks.choose(theme: theme.id) } label: {
            VStack(spacing: 7) {
                ThemePicture(theme: theme.file)
                    .frame(height: 56)
                    .overlay {
                        if isChosen { RoundedRectangle(cornerRadius: 13).strokeBorder(Color.accentColor, lineWidth: 2.5).padding(-4) }
                    }
                // Said here: the row's own text is a lighter one, and the panel would take it.
                Text(theme.name).font(.system(size: 12, weight: isChosen ? .semibold : .regular)).foregroundStyle(Color.primary)
                    .lineLimit(1).frame(height: 16)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(theme.name)
        .accessibilityLabel(theme.name)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private func move(_ steps: Int) {
        let at = themes.firstIndex { $0.id == chosen } ?? 0
        guard themes.indices.contains(at + steps) else { return }
        Looks.choose(theme: themes[at + steps].id)
    }

    /// Closes the panel first: what comes next has a window of its own.
    private func leave(_ then: @escaping () -> Void) {
        dismiss()
        DispatchQueue.main.async(execute: then)
    }
}

/// A theme's light half and its dark half, in its font.
struct ThemePicture: View {
    let theme: ThemeFile?

    var body: some View {
        let face = Fonts.face(named: theme?.font) ?? .sans
        HStack(spacing: 0) {
            ThemeHalf(side: theme?.light, scheme: .light, face: face)
            ThemeHalf(side: theme?.dark, scheme: .dark, face: face)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.12), lineWidth: 1) }
    }
}

/// "Aa" in the text's colour over a bar in the links', on the page. A side the theme does not have is Plain's own.
private struct ThemeHalf: View {
    let side: ThemeFile.Side?
    let scheme: ColorScheme
    let face: Theme.Face

    var body: some View {
        VStack(spacing: 3) {
            Text("Aa").font(face.font(16).weight(.semibold)).foregroundStyle(color(side?.text, .textColor))
            Capsule().fill(color(side?.accent, .linkColor)).frame(width: 21, height: 3)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(color(side?.page, .textBackgroundColor))
        // The system's colours too are those of this half, whichever the Mac shows.
        .environment(\.colorScheme, scheme)
    }

    private func color(_ themed: ThemeFile.Color?, _ plain: NSColor) -> Color { Color(nsColor: themed.map { NSColor($0) } ?? plain) }
}
