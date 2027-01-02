import SwiftUI
import AVFoundation
import VisionKit
import PlainKit

/// One try at a code, scanned or pasted, whichever screen it came from.
@MainActor
private final class Pairing: ObservableObject {
    enum Stage: Equatable { case ready,connecting(name:String),failed(PairingFailure),done }
    @Published private(set) var stage=Stage.ready
    private var code:PairingCode?
    private var work:Task<Void,Never>?
    let document:Document
    let known:PairedMac?
    init(document:Document,known:PairedMac?) { self.document=document;self.known=known }

    func use(_ text:String) {
        if stage == .done { return }
        if case .connecting=stage { return }
        guard let code=PairingCode(text) else { stage = .failed(.notPlain);return }
        self.code=code;connect()
    }
    func connect() {
        guard let code else { return }
        work?.cancel()
        stage = .connecting(name:known?.name ?? code.name)
        work=Task {
            let failure=await document.pair(code,for:known)
            guard !Task.isCancelled else { return }
            stage=failure.map { .failed($0) } ?? .done
        }
    }
    /// Back to no code at all. A Mac that was still being asked is not added.
    func reset() { work?.cancel();code=nil;stage = .ready }
}

/// Adds the Mac whose code is scanned. With `known`, scans the new code of a Mac that is already here.
struct AddMacScreen: View {
    private let known:PairedMac?
    private let phone:ColorScheme
    @StateObject private var pairing:Pairing
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var camera=Camera.asking
    @State private var typing=false
    private enum Camera { case asking,ready,refused }

    /// `phone` is light or dark as the iPhone is: these screens are dark, and the one to type the code is not theirs.
    init(document:Document,known:PairedMac?=nil,phone:ColorScheme) {
        self.known=known;self.phone=phone
        _pairing=StateObject(wrappedValue:Pairing(document:document,known:known))
    }
    var body:some View {
        NavigationStack {
            Group {
                if case .failed(let failure)=pairing.stage,case .noAnswer=failure { noAnswer(failure) }
                else if camera == .refused { noCamera }
                else { scanner }
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .navigationTitle(known == nil ? "Add a Mac" : "Scan New Code").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.topBarLeading) { Button("Close",systemImage:"xmark") { dismiss() }.labelStyle(.iconOnly) } }
            .toolbarBackground(.hidden,for:.navigationBar)
            .toolbarColorScheme(.dark,for:.navigationBar)
            .navigationDestination(isPresented:$typing) { TypeCodeScreen(pairing:pairing) }
        }
        // The camera's screens are dark whatever the iPhone is, the status bar too. No scheme at all would keep the last one.
        .preferredColorScheme(typing ? phone : .dark)
        .task { await askForCamera() }
        .onChange(of:typing) { pairing.reset() }
        .onChange(of:pairing.stage) { _,stage in if stage == .done { dismiss() } }
        .onDisappear { pairing.reset() }
    }
    private func askForCamera() async {
        #if DEBUG || PLAIN_TESTING
        if ScanStandIn.text != nil { camera = .ready;return }
        #endif
        guard DataScannerViewController.isSupported,await AVCaptureDevice.requestAccess(for:.video) else { camera = .refused;return }
        camera=DataScannerViewController.isAvailable ? .ready : .refused
    }
    private var scanner:some View {
        GeometryReader { place in
            // At the largest text sizes the frame leaves the room to the words.
            let side:CGFloat=textSize.isAccessibilitySize ? 150 : 282
            VStack(spacing:0) {
                Corners().stroke(.white,style:StrokeStyle(lineWidth:4,lineCap:.round)).frame(width:side,height:side).accessibilityHidden(true)
                    .background { Shade(hole:side).opacity(camera == .ready ? 0.45 : 0) }
                    .padding(.top,place.size.height*(textSize.isAccessibilitySize ? 0.02 : 0.165))
                ScrollView { words.padding(.horizontal,24).padding(.top,textSize.isAccessibilitySize ? 16 : 44).frame(maxWidth:.infinity) }.scrollBounceBehavior(.basedOnSize)
                PlateButton("Type the Code Instead") { typing=true }.padding(.vertical,16)
            }.frame(maxWidth:.infinity)
        }
        .background { ZStack { Color.black;if camera == .ready { CodeCamera { pairing.use($0) } failed: { camera = .refused } } }.ignoresSafeArea() }
    }
    @ViewBuilder private var words:some View {
        switch pairing.stage {
        case .connecting(let name): HStack(spacing:10) { ProgressView().tint(.white);Text("Connecting to "+name).font(.headline) }.foregroundStyle(.white).accessibilityElement(children:.combine)
        case .failed(let failure): Words(title:failure.title,detail:failure.detail)
        default: Words(title:"Scan the code on your Mac",detail:"It is in Plain's Settings, under iPhone.")
        }
    }
    private var noCamera:some View {
        Notice(title:"Plain can't use the camera",detail:"Allow it in the iPhone's settings.") {
            PlateButton("Open iPhone Settings",filled:true) { if let url=URL(string:UIApplication.openSettingsURLString) { openURL(url) } }
            PlateButton("Type the Code Instead") { typing=true }
        }
    }
    private func noAnswer(_ failure:PairingFailure) -> some View {
        Notice(title:failure.title,detail:failure.detail) {
            PlateButton("Try Again",filled:true) { pairing.connect() }
            PlateButton("Scan Another Code") { pairing.reset() }
        }
    }
}

/// The code as text, for an iPhone without its camera or a Mac that is not at hand.
private struct TypeCodeScreen: View {
    @ObservedObject var pairing:Pairing
    @ObservedObject private var colors=Colors.shared
    @State private var text=""
    private var theme:PhoneTheme { colors.theme }
    private var ready:Bool { if case .connecting=pairing.stage { return false };return !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
    var body:some View {
        List { ThemedRows {
            Section {
                // Dots, as it holds the token: whoever reads it can open the Mac's files.
                SecureField("Code",text:$text).foregroundStyle(theme.words).textContentType(.oneTimeCode).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Paste") { if let pasted=UIPasteboard.general.string { text=pasted } }
            } footer: {
                switch pairing.stage {
                case .connecting(let name): HStack(spacing:8) { ProgressView();Text("Connecting to "+name) }.foregroundStyle(theme.aside).accessibilityElement(children:.combine)
                case .failed(let failure): VStack(alignment:.leading,spacing:2) { Text(failure.title).fontWeight(.semibold).foregroundStyle(theme.isPlain ? Color.primary : theme[.text]);Text(failure.detail).foregroundStyle(theme.aside) }
                default: Text("On your Mac, open Plain's Settings, then iPhone, then Show as Text.").foregroundStyle(theme.aside)
                }
            }
            Section {
                Button { pairing.use(text) } label: { Text(pairing.known == nil ? "Add Mac" : "Use New Code").fontWeight(.semibold).foregroundStyle(theme.style(ready ? .page : .muted,or:.primary)).frame(maxWidth:.infinity).padding(.vertical,6) }
                    .buttonStyle(.borderedProminent).listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                    .disabled(!ready)
            }
        } }
        .themedList("Type the Code").environment(\.theme,theme)
    }
}

// MARK: The parts of the dark screens

private struct Words: View {
    let title:String
    let detail:String
    var body:some View {
        VStack(spacing:6) { Text(title).font(.headline);Text(detail).font(.subheadline).foregroundStyle(.white.opacity(0.7)) }
            .foregroundStyle(.white).multilineTextAlignment(.center).accessibilityElement(children:.combine)
    }
}
/// What is in the way, and the ways on.
private struct Notice<Actions:View>: View {
    let title:String
    let detail:String
    @ViewBuilder let actions:Actions
    var body:some View {
        GeometryReader { place in
            ScrollView {
                VStack(spacing:12) { Spacer(minLength:0);Words(title:title,detail:detail);Spacer(minLength:0);actions }
                    .padding(.horizontal,24).padding(.bottom,16).frame(maxWidth:.infinity,minHeight:place.size.height)
            }.scrollBounceBehavior(.basedOnSize)
        }.background(Color(white:0.11).ignoresSafeArea())
    }
}
private struct PlateButton: View {
    let title:String
    let filled:Bool
    let action:()->Void
    init(_ title:String,filled:Bool=false,action:@escaping()->Void) { self.title=title;self.filled=filled;self.action=action }
    var body:some View {
        Button(action:action) {
            Text(title).fontWeight(filled ? .semibold : .regular).multilineTextAlignment(.center)
                .padding(.horizontal,24).padding(.vertical,12).frame(minWidth:234,minHeight:50)
                .foregroundStyle(filled ? .black : .white).background(filled ? AnyShapeStyle(.white) : AnyShapeStyle(.white.opacity(0.2)),in:.capsule)
        }.buttonStyle(.plain)
    }
}
/// The camera's picture is darker around the frame, as far as any screen goes.
private struct Shade: View {
    let hole:CGFloat
    var body:some View {
        Rectangle().overlay { RoundedRectangle(cornerRadius:28).frame(width:hole,height:hole).blendMode(.destinationOut) }.compositingGroup()
            .foregroundStyle(.black).frame(width:3000,height:3000).allowsHitTesting(false).accessibilityHidden(true)
    }
}
private struct Corners: Shape {
    func path(in rect:CGRect) -> Path {
        let radius:CGFloat=28,arm:CGFloat=18
        var path=Path()
        for (x,y,right,down) in [(rect.minX,rect.minY,1.0,1.0),(rect.maxX,rect.minY,-1.0,1.0),(rect.maxX,rect.maxY,-1.0,-1.0),(rect.minX,rect.maxY,1.0,-1.0)] {
            path.move(to:CGPoint(x:x,y:y+down*(radius+arm)))
            path.addLine(to:CGPoint(x:x,y:y+down*radius))
            path.addQuadCurve(to:CGPoint(x:x+right*radius,y:y),control:CGPoint(x:x,y:y))
            path.addLine(to:CGPoint(x:x+right*(radius+arm),y:y))
        }
        return path
    }
}

// MARK: The camera

/// The system's scanner, looking for QR codes only. Each code it sees is told once while it stays in view.
private struct CodeCamera: UIViewControllerRepresentable {
    let found:(String)->Void
    let failed:()->Void
    func makeUIViewController(context:Context) -> UIViewController {
        #if DEBUG || PLAIN_TESTING
        if let text=ScanStandIn.text { return ScanStandIn(text,found:found) }
        #endif
        return ScannerController(found:found,failed:failed)
    }
    func updateUIViewController(_ controller:UIViewController,context:Context) {}
}
private final class ScannerController:UIViewController,DataScannerViewControllerDelegate {
    private let scanner=DataScannerViewController(recognizedDataTypes:[.barcode(symbologies:[.qr])],isGuidanceEnabled:false)
    private let found:(String)->Void
    private let failed:()->Void
    private var last:String?
    init(found:@escaping(String)->Void,failed:@escaping()->Void) { self.found=found;self.failed=failed;super.init(nibName:nil,bundle:nil) }
    required init?(coder:NSCoder) { fatalError() }
    override func viewDidLoad() {
        super.viewDidLoad()
        scanner.delegate=self
        addChild(scanner);scanner.view.frame=view.bounds;scanner.view.autoresizingMask=[.flexibleWidth,.flexibleHeight]
        view.addSubview(scanner.view);scanner.didMove(toParent:self)
    }
    override func viewDidAppear(_ animated:Bool) { super.viewDidAppear(animated);last=nil;do { try scanner.startScanning() } catch { failed() } }
    override func viewWillDisappear(_ animated:Bool) { super.viewWillDisappear(animated);scanner.stopScanning() }
    func dataScanner(_ dataScanner:DataScannerViewController,didAdd addedItems:[RecognizedItem],allItems:[RecognizedItem]) { read(addedItems) }
    func dataScanner(_ dataScanner:DataScannerViewController,didUpdate updatedItems:[RecognizedItem],allItems:[RecognizedItem]) { read(updatedItems) }
    func dataScanner(_ dataScanner:DataScannerViewController,becameUnavailableWithError error:DataScannerViewController.ScanningUnavailable) { failed() }
    private func read(_ items:[RecognizedItem]) {
        for case .barcode(let code) in items {
            guard let text=code.payloadStringValue,text != last else { continue }
            last=text;found(text)
        }
    }
}
#if DEBUG || PLAIN_TESTING
/// A simulator has no camera: a test says what it would have read, or nothing with an empty text.
private final class ScanStandIn:UIViewController {
    static var text:String? { ProcessInfo.processInfo.environment["PLAIN_TEST_SCAN"] }
    private let text:String
    private let found:(String)->Void
    init(_ text:String,found:@escaping(String)->Void) { self.text=text;self.found=found;super.init(nibName:nil,bundle:nil) }
    required init?(coder:NSCoder) { fatalError() }
    override func viewDidAppear(_ animated:Bool) { super.viewDidAppear(animated);view.backgroundColor=UIColor(white:0.25,alpha:1);if !text.isEmpty { found(text) } }
}
#endif
