import SwiftUI
import UIKit
import UniformTypeIdentifiers
import PlainKit

extension UTType { static let plainTheme=UTType(exportedAs:"com.clementrog.plain.theme") }

/// A theme that came in, as a file or in a link: the sheet that asks before it is kept, over whatever is on screen.
@MainActor
enum AddTheme {
    private static var task:Task<Void,Never>?
    static func receive(_ incoming:IncomingFile) {
        task?.cancel()
        task=Task {
            defer { incoming.finished() }
            do {
                guard let data=try await read(incoming.url) else { return }
                let arrival=try PhoneTheme.arrival(data)
                await show(arrival)
            } catch { await refuse(error) }
        }
    }
    /// Nil for a link that is not one to a theme. A file may have to come from iCloud first.
    private nonisolated static func read(_ url:URL) async throws -> Data? {
        guard url.isFileURL else { return PhoneTheme.data(in:url) }
        return try await Task.detached {
            var error:NSError?,result:Result<Data,Error>?
            NSFileCoordinator().coordinate(readingItemAt:url,options:.withoutChanges,error:&error) { url in result=Result { try PhoneTheme.data(at:url) } }
            if let error { throw error }
            return try result?.get()
        }.value
    }
    private static func show(_ arrival:PhoneTheme.Arrival) async {
        guard let host=await host() else { return }
        func sheet(measured:Bool=false) -> AddThemeSheet {
            AddThemeSheet(theme:arrival.theme,replaces:arrival.replaces,font:Colors.shared.fonts.shown(with:arrival.theme),measured:measured) { [weak host] add in
                host?.dismiss(animated:true) {
                    guard add else { return }
                    do { try Colors.shared.add(arrival) } catch { Task { await refuse(error,arrival.theme.name) } }
                }
            }
        }
        let shown=UIHostingController(rootView:sheet())
        if let presentation=shown.sheetPresentationController {
            presentation.detents=[.custom { context in
                let all=UIHostingController(rootView:sheet(measured:true)).sizeThatFits(in:CGSize(width:host.view.bounds.width,height:UIView.layoutFittingExpandedSize.height))
                return min(all.height,context.maximumDetentValue)
            }]
            presentation.prefersGrabberVisible=true
        }
        host.present(shown,animated:true)
    }
    private static func refuse(_ error:Error,_ name:String?=nil) async {
        let (theme,words)=PhoneTheme.problem(error)
        let alert=UIAlertController(title:"\(name ?? theme ?? "This theme") can’t be added",message:words,preferredStyle:.alert)
        alert.addAction(UIAlertAction(title:"OK",style:.default))
        await host()?.present(alert,animated:true)
    }
    /// What is on top on screen: a note, Settings. Waits for a window, and for what is coming or leaving. What an
    /// earlier theme asked is closed.
    private static func host() async -> UIViewController? {
        while !Task.isCancelled {
            if var top=IncomingFiles.shared.connectedScene?.keyWindow?.rootViewController {
                while let next=top.presentedViewController { top=next }
                if top is UIHostingController<AddThemeSheet> { if !top.isBeingDismissed { top.dismiss(animated:true) } }
                else if top.viewIfLoaded?.window != nil,!top.isBeingPresented,!top.isBeingDismissed { return top }
            }
            try? await Task.sleep(for:.milliseconds(50))
        }
        return nil
    }
}

/// "Add the theme Harbor?", with a short note in its light and in its dark.
struct AddThemeSheet: View {
    let theme:PhoneTheme
    let replaces:Bool
    let font:PhoneFont
    /// As high as what is in it, to find the height of the sheet: nothing scrolls.
    let measured:Bool
    let close:(_ add:Bool)->Void
    @Environment(\.dynamicTypeSize) private var phoneSize
    @ScaledMetric(relativeTo:.body) private var points=13.5
    var body:some View {
        VStack(spacing:0) {
            if measured { content } else { ScrollView { content }.scrollBounceBehavior(.basedOnSize) }
            ViewThatFits(in:.horizontal) {
                HStack(spacing:12) { cancel;add }
                VStack(spacing:12) { add;cancel }
            }.padding(.horizontal,20).padding(.top,12).padding(.bottom,12)
        }.background(Color(uiColor:.systemBackground).ignoresSafeArea())
    }
    private var content:some View {
        VStack(alignment:.leading,spacing:4) {
            Text(replaces ? "Replace your theme \(theme.name)?" : "Add the theme \(theme.name)?").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if let author=theme.author { Text("Made by \(author)").font(.subheadline).foregroundStyle(.secondary) }
            sides.clipShape(.rect(cornerRadius:20))
                .overlay { RoundedRectangle(cornerRadius:20).strokeBorder(Color(red:0.5,green:0.5,blue:0.5,opacity:0.3),lineWidth:0.5) }
                .padding(.top,16).environment(\.theme,theme)
                .accessibilityElement(children:.ignore).accessibilityLabel("A note in \(theme.name), light and dark")
        }
        .frame(maxWidth:.infinity,alignment:.leading).padding(EdgeInsets(top:42,leading:20,bottom:28,trailing:20))
    }
    /// Side by side, or one over the other with the largest letters.
    @ViewBuilder private var sides:some View {
        if phoneSize.isAccessibilitySize { VStack(spacing:0) { side(.light,points:min(points,28));side(.dark,points:min(points,28)) } }
        else { HStack(spacing:0) { side(.light,points:min(points,15));side(.dark,points:min(points,15)) } }
    }
    private func side(_ scheme:ColorScheme,points:CGFloat) -> some View {
        ThemeSample(font:font,points:points,gap:8)
            .padding(EdgeInsets(top:16,leading:16,bottom:16,trailing:12))
            .background(theme[.page]).environment(\.colorScheme,scheme)
    }
    private var cancel:some View {
        Button { close(false) } label: { Text("Cancel").fontWeight(.semibold).foregroundStyle(Color.primary).frame(maxWidth:.infinity) }
            .buttonStyle(.bordered).tint(.gray).buttonBorderShape(.capsule).controlSize(.large)
    }
    private var add:some View {
        Button { close(true) } label: { Text(replaces ? "Replace" : "Add").fontWeight(.semibold).frame(maxWidth:.infinity) }
            .buttonStyle(.borderedProminent).tint(.blue).buttonBorderShape(.capsule).controlSize(.large)
    }
}
