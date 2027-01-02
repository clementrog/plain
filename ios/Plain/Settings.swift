import SwiftUI
import UIKit
import PlainKit

/// The size of every note, as chosen in Settings and kept on this iPhone. Their font is in Colors.swift.
struct TextChoice: Equatable {
    static let followsKey="TextFollowsPhone",sizeKey="TextSize"
    /// As the iPhone's own text size, until he says otherwise.
    var follows=true
    /// 0 until he first chooses one.
    var size=0.0

    static var kept:Self {
        let kept=UserDefaults.standard
        return Self(follows:kept.object(forKey:followsKey) as? Bool ?? true,size:kept.double(forKey:sizeKey))
    }
    @MainActor func apply(_ traits:UITraitCollection = .current) {
        PlainPhoneEditor.useText(size:follows || size <= 0 ? nil : size,traits:traits)
    }
    #if DEBUG || PLAIN_TESTING
    /// A test run starts from nothing chosen, unless it looks at what an earlier launch kept.
    static func forget() {
        let environment=ProcessInfo.processInfo.environment
        guard environment["PLAIN_TEST_SCREEN"] != nil || environment["XCTestConfigurationFilePath"] != nil,environment["PLAIN_TEST_KEPT"] == nil else { return }
        for key in [followsKey,sizeKey,Colors.appearanceKey,Colors.themeKey,Colors.fontKey,Colors.fontWinsKey,Colors.monoKey] { UserDefaults.standard.removeObject(forKey:key) }
        try? FileManager.default.removeItem(at:PhoneTheme.yoursFolder)
    }
    #endif
}

struct SettingsScreen: View {
    @ObservedObject var document:Document
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var phoneSize
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var colors=Colors.shared
    @AppStorage(TextChoice.followsKey) private var follows=true
    @AppStorage(TextChoice.sizeKey) private var size=0.0
    @State private var opened=false
    @State private var adding=false
    /// Counts the times the notes' size was set: the sample is drawn after, with it.
    @State private var drawn=0
    private var theme:PhoneTheme { colors.theme }
    private var choice:TextChoice { TextChoice(follows:follows,size:size) }
    private var traits:UITraitCollection { UITraitCollection(preferredContentSizeCategory:UIContentSizeCategory(phoneSize)) }
    var body:some View {
        NavigationStack {
            List { ThemedRows {
                Section {
                    TextSample(drawn:drawn,font:colors.fonts.shown)
                    NavigationLink { FontScreen() } label: { LabeledContent { FontName(font:colors.fonts.shown,quiet:true) } label: { words("Font") } }
                    Toggle(isOn:$follows) { words("Use the iPhone's text size") }.tint(theme.isPlain ? nil : theme[.track])
                    if !follows {
                        Slider(value:$size,in:PlainPhoneEditor.textSizes.doubles,step:1) { Text("Text size") }
                            minimumValueLabel: { words("A").font(.system(size:15)) } maximumValueLabel: { words("A").font(.system(size:24)) }
                    }
                } header: { aside("Text") }
                Section {
                    AppearancePicker(large:phoneSize.isAccessibilitySize)
                    NavigationLink { ThemeScreen() } label: { LabeledContent { Text(theme.name).foregroundStyle(theme.quiet) } label: { words("Theme") } }
                } header: { aside("Colors") }
                Section {
                    ForEach(document.macs) { mac in
                        NavigationLink(value:mac.id) { LabeledContent { MacStateLabel(state:document.macStates[mac.id]) } label: { words(mac.name) } }
                    }
                    Button("Add a Mac") { adding=true }
                } header: { aside("Macs") } footer: {
                    if document.macs.isEmpty { aside("Open and edit a Mac's files here. That Mac needs Plain too.") }
                }
                Section { Button("Send Feedback") { openURL(About.feedbackURL) } } footer: { aside("Plain "+About.version) }
            } }
            .themedList("Settings")
            .toolbar { ToolbarItem(placement:.topBarTrailing) { Button("Close",systemImage:"xmark") { dismiss() }.labelStyle(.iconOnly).tint(theme.bar ?? .primary) } }
            .navigationDestination(for:String.self) { MacScreen(document:document,id:$0) }
        }
        .environment(\.theme,theme)
        .onChange(of:follows) { _,follows in
            // The slider starts from the size he was reading at.
            if !follows,size <= 0 { size=min(max(PlainPhoneEditor.phoneTextSize(traits).rounded(),PlainPhoneEditor.textSizes.lowerBound),PlainPhoneEditor.textSizes.upperBound) }
        }
        .onChange(of:choice) { draw() }
        .onChange(of:phoneSize) { draw() }
        .onAppear { if !opened { opened=true;draw();document.checkMacs() } }
        .onChange(of:phase) { _,phase in if phase == .active { document.checkMacs() } }
        .fullScreenCover(isPresented:$adding) { AddMacScreen(document:document,phone:scheme) }
    }
    private func draw() { choice.apply(traits);drawn += 1 }
    private func words(_ text:String) -> Text { Text(text).foregroundStyle(theme.words) }
    private func aside(_ text:String) -> Text { Text(text).foregroundStyle(theme.aside) }
}
private extension ClosedRange where Bound == CGFloat { var doubles:ClosedRange<Double> { Double(lowerBound)...Double(upperBound) } }

/// A few words as they look in a note now.
private struct TextSample: View {
    let drawn:Int
    let font:PhoneFont
    @Environment(\.theme) private var theme
    var body:some View {
        let body=PlainPhoneEditor.textFont()
        VStack(alignment:.leading,spacing:6) {
            Text("Launch plan").font(Font(PlainPhoneEditor.textFont(bold:true,title:true)))
            Text("Send a \(Text("quiet").font(Font(PlainPhoneEditor.textFont(bold:true)))) first build to a few testers, then ask for notes.")
                .font(Font(body)).lineSpacing(max(0,PlainPhoneEditor.textLineHeight-body.lineHeight))
        }
        .foregroundStyle(theme.words).fixedSize(horizontal:false,vertical:true).padding(.vertical,4)
        .accessibilityElement(children:.combine).accessibilityIdentifier("TextSample")
    }
}

private struct MacStateLabel: View {
    let state:MacState?
    @Environment(\.theme) private var theme
    var body:some View {
        if let state { Text(state.words).foregroundStyle(theme.quiet) } else { ProgressView().accessibilityLabel("Checking") }
    }
}

private struct MacScreen: View {
    @ObservedObject var document:Document
    let id:String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.theme) private var theme
    @State private var scanning=false
    @State private var removing=false
    var body:some View {
        // Gone for the moment it takes to leave the screen of a Mac that was removed.
        if let mac=document.macs.first(where:{ $0.id == id }) { details(mac) }
    }
    private func details(_ mac:PairedMac) -> some View {
        let state=document.macStates[mac.id]
        return List { ThemedRows {
            Section {
                LabeledContent { Text(mac.host).foregroundStyle(theme.quiet) } label: { Text("Address").foregroundStyle(theme.words) }
                LabeledContent { MacStateLabel(state:state) } label: { Text("Connection").foregroundStyle(theme.words) }
                if state == .unreachable { Button("Try Again") { document.checkAgain(mac) } }
                if state == .needsNewCode { Button("Scan New Code") { scanning=true } }
            } footer: {
                if state == .unreachable { Text(PairingFailure.checkMac).foregroundStyle(theme.aside) }
                if state == .needsNewCode { Text("That Mac has a new code. It is in Plain's Settings there, under iPhone.").foregroundStyle(theme.aside) }
            }
            if case .connected(let folders?)=state,!folders.isEmpty {
                Section { ForEach(folders,id:\.self) { Text($0).foregroundStyle(theme.words) } } header: { Text("Folders you can open").foregroundStyle(theme.aside) } footer: { Text("Change them in Plain on that Mac.").foregroundStyle(theme.aside) }
            }
            Section { Button("Remove This Mac",role:.destructive) { removing=true } }
        } }
        .themedList(mac.name)
        .task { await document.check(mac) }
        .alert("Remove \(mac.name)?",isPresented:$removing) {
            Button("Cancel",role:.cancel) {}
            Button("Remove",role:.destructive) { Task { await document.removeMac(mac);if !document.macs.contains(mac) { dismiss() } } }
        } message: { Text("Its files leave this iPhone. Nothing changes on the Mac.") }
        .fullScreenCover(isPresented:$scanning) { AddMacScreen(document:document,known:mac,phone:scheme) }
    }
}

/// What tells one build of Plain from another, as About.swift does on the Mac: a report names the build it is about.
enum About {
    private static var info:[String:Any] { Bundle.main.infoDictionary ?? [:] }
    static var version:String { info["CFBundleShortVersionString"] as? String ?? "?" }
    private static var build:String { (info["PlainBuildCommit"] as? String).map { String($0.prefix(7)) } ?? "commit unknown" }
    /// iOS and the iPhone's model, such as "iOS 26.5 (23F79), iPhone18,1".
    private static var phone:String {
        var system=utsname();uname(&system)
        let model=withUnsafeBytes(of:&system.machine) { String(decoding:$0.prefix { $0 != 0 },as:UTF8.self) }
        let os=ProcessInfo.processInfo.operatingSystemVersionString.replacingOccurrences(of:"Version ",with:"").replacingOccurrences(of:"Build ",with:"")
        return "iOS \(os), \(model)"
    }
    /// A new issue in Plain's public repository, with this build and this iPhone filled in. The browser sends it.
    static var feedbackURL:URL {
        func encoded(_ text:String) -> String { text.addingPercentEncoding(withAllowedCharacters:.alphanumerics) ?? "" }
        let title="Plain \(version) (\(build)) on iPhone"
        return URL(string:"https://github.com/clementrog/plain/issues/new?title=\(encoded(title))&body=\(encoded("\n\n\n--\nPlain \(version) (\(build))\n\(phone)\n"))")!
    }
}
