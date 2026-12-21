import SwiftUI
import UIKit
import UniformTypeIdentifiers
import PlainKit

@main
struct PlainApp: App {
    @UIApplicationDelegateAdaptor(PlainAppDelegate.self) private var delegate
    @StateObject private var document=Document()
    var body: some Scene { WindowGroup { PlainScreen(document:document).preferredColorScheme(fixtureScheme) } }
    private var fixtureScheme:ColorScheme? {
        #if DEBUG || PLAIN_TESTING
        if let screen=ProcessInfo.processInfo.environment["PLAIN_TEST_SCREEN"] { return screen == "dark" || screen.hasSuffix("-dark") ? .dark : .light }
        #endif
        return nil
    }
}

private struct PlainScreen: View {
    @ObservedObject var document:Document
    @ObservedObject private var incoming=IncomingFiles.shared
    @State private var started=false
    @State private var processOpened=false
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var search=""
    @State private var settings=false
    @State private var files=false
    @State private var folders=false
    @State private var contents=false
    @State private var share:ShareFile?
    @State private var shareChoices:(clean:ShareFile,original:ShareFile)?
    @State private var unsaved=false
    @State private var keepConflicts=false
    @State private var pending:(()->Void)?
    @State private var choices:[Recent]=[]
    @State private var editor:PlainPhoneEditor?
    @State private var keyboardVisible=false
    @State private var selected=false
    @State private var compact=false
    @State private var scrollAnchor:CGFloat=0
    var body: some View {
        NavigationStack {
            Group {
                if let recent=document.current { reader(recent) }
                else { recentList }
            }
            .toolbar {
                if let current=document.current {
                    ToolbarItem(placement:.topBarLeading) { Button("Recents",systemImage:"chevron.left") { leaving { Task { await document.close();editor=nil } } }.labelStyle(.iconOnly) }
                    ToolbarItem(placement:.principal) {
                        VStack(spacing:2) {
                            Text((document.dirty ? "• " : "")+current.name).font(.headline).lineLimit(1)
                            Text(current.place).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    ToolbarItem(placement:.topBarTrailing) {
                        if document.dirty && document.editable { Button("Save") { save() }.disabled(document.busy).fontWeight(.semibold) }
                    }
                    ToolbarItem(placement:.topBarTrailing) {
                        Menu {
                            Button("Share",systemImage:"square.and.arrow.up") {
                                guard document.loaded,document.current?.id == current.id else { return }
                                let original=ShareFile(bytes:document.bytes,name:current.name)
                                if let clean=document.bytesWithoutNotes {
                                    shareChoices=(ShareFile(bytes:clean,name:current.name),original)
                                } else { share=original }
                            }.disabled(!document.loaded)
                        } label: { Image(systemName:"ellipsis") }.accessibilityLabel("More")
                    }
                }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(document.current == nil ? .hidden : .visible,for:.navigationBar)
            .toolbarBackground(Color.phoneBackground,for:.navigationBar)
            .toolbarBackground(.visible,for:.navigationBar)
        }
        .background(Color.phoneBackground.ignoresSafeArea())
        .onReceive(NotificationCenter.default.publisher(for:UIResponder.keyboardWillShowNotification)) { _ in keyboardVisible=true }
        .onReceive(NotificationCenter.default.publisher(for:UIResponder.keyboardWillHideNotification)) { _ in keyboardVisible=false }
        .task {
            // Dismissing full-screen media can run this task again. Keep the open editor.
            guard !started else { return }
            await document.start {
                started=true
                openForProcessMeasurement()
                if let request=incoming.request { receive(request) }
            }
        }
        .onReceive(incoming.$request) { request in if started,let request { receive(request) } }
        .onChange(of:document.current?.id) { _,_ in selected=false;compact=false;scrollAnchor=0;contents=false }
        .onChange(of:phase) { _,value in
            if value == .active { document.startPolling();document.embeds?.recheck();Task { await document.verifyCurrent();await document.refresh() } }
            else { document.stopPolling();Task { await document.flush() } }
        }
        .sheet(isPresented:$settings) { MacSettings(document:document) }
        .sheet(isPresented:$files) { FilePicker { url in files=false;receive(IncomingFile(url:url,inPlace:true)) } }
        .sheet(isPresented:$folders) {
            FilePicker(folder:document.current.map { URL(fileURLWithPath:$0.source.path).deletingLastPathComponent() }) { url in folders=false;Task { await document.grantFolder(url) } }
        }
        .sheet(isPresented:$contents) {
            NavigationStack {
                List(Array((editor?.headings ?? []).enumerated()),id:\.offset) { _,heading in
                    Button { editor?.jump(to:heading.position);contents=false } label: { Text(heading.title).font(heading.level == 1 ? .body.weight(.semibold) : .body).padding(.leading,CGFloat(max(0,heading.level-1))*16).foregroundStyle(Color.primary) }
                    .buttonStyle(.plain).listRowSeparator(.hidden)
                }
                .listStyle(.plain).scrollContentBackground(.hidden).background(Color.phoneBackground)
                .navigationTitle("Contents").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.topBarTrailing) { Button("Close",systemImage:"xmark") { contents=false }.labelStyle(.iconOnly).tint(.primary) } }
            }.presentationDetents([.medium,.large]).presentationDragIndicator(.visible).presentationBackground(Color.phoneBackground)
        }
        .sheet(item:$share) { $0 }
        .confirmationDialog("Share a copy",isPresented:Binding(get:{ shareChoices != nil },set:{ if !$0 { shareChoices=nil } }),presenting:shareChoices) { copies in
            Button("Share Without Notes") { share=copies.clean }
            Button("Share With Notes") { share=copies.original }
            Button("Cancel",role:.cancel) {}
        }
        .alert("Save changes to \(document.current?.name ?? "this file")?",isPresented:$unsaved) {
            Button("Save") { save() }.disabled(!document.editable)
            Button("Don't Save",role:.destructive) { Task { await document.discard();let action=pending;pending=nil;action?() } }
            Button("Cancel",role:.cancel) { pending=nil }
        }
        .confirmationDialog("Keep your version of unresolved lines?",isPresented:$keepConflicts,titleVisibility:.visible) { Button("Save keeping mine") { Task { if await document.save(keepingMine:true) { let action=pending;pending=nil;action?() } } };Button("Cancel",role:.cancel) { pending=nil } }
        .confirmationDialog("Choose where this copy belongs",isPresented:Binding(get:{ !choices.isEmpty },set:{ if !$0 { choices=[] } }),titleVisibility:.visible) {
            ForEach(choices) { recent in Button(recent.place) { choices=[];Task { await document.open(recent) } } }
            Button("Cancel",role:.cancel) { choices=[] }
        }
    }
    private var recentList: some View {
        let matches=document.recents.filter { $0.matches(search) }
        return VStack(spacing:0) {
            HStack {
                Text("Plain").font(.system(size:34,weight:.bold)).tracking(-0.85)
                Spacer()
                Button { files=true } label: { Image(systemName:"folder").font(.system(size:22)).frame(width:46,height:46).glassEffect(.regular,in:.circle) }.accessibilityLabel("Open from Files")
                Button { settings=true } label: { Image(systemName:"gearshape").font(.system(size:22)).frame(width:46,height:46).glassEffect(.regular,in:.circle) }.accessibilityLabel("Settings")
            }.foregroundStyle(.primary).frame(height:52).padding(.horizontal,20).padding(.top,5)
            HStack(spacing:8) {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                TextField("Search files and folders",text:$search).accessibilityIdentifier("Search")
            }.font(.system(size:17)).padding(.horizontal,12).frame(height:44).background(Color(.systemGray6),in:.capsule).padding(.horizontal,20).padding(.top,13)
            ScrollView {
                LazyVStack(alignment:.leading,spacing:0) {
                    Text("Recents").font(.system(size:20,weight:.bold)).padding(.horizontal,20).padding(.bottom,11)
                    if document.recents.isEmpty {
                        ContentUnavailableView { Label("No recent files",systemImage:"doc.text") } actions: { Button("Open from Files") { files=true };Button("Add a Mac") { settings=true } }
                    } else if matches.isEmpty {
                        ContentUnavailableView("No results for \"\(search)\"",systemImage:"magnifyingglass")
                    }
                    ForEach(matches) { recent in
                        Button { FrameMetrics.beginOpen();Task { await document.open(recent) } } label: {
                            HStack(spacing:0) {
                                Color.clear.frame(width:16,height:1)
                                Image(systemName:"doc.text").font(.system(size:20)).foregroundStyle(.secondary).frame(width:34,alignment:.leading)
                                HStack(spacing:8) {
                                    VStack(alignment:.leading,spacing:2) {
                                        Text(recent.name).font(.body.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                                        Text(recent.place).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer(minLength:0)
                                    Text(recentTime(recent.modified)).font(.subheadline).foregroundStyle(.secondary).fixedSize()
                                    Image(systemName:"chevron.right").font(.system(size:11)).foregroundStyle(.tertiary)
                                }.padding(.vertical,8).frame(minHeight:63).overlay(alignment:.bottom) { Color(.separator).frame(height:0.5) }
                            }.padding(.horizontal,20).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    if let error=document.recentsError {
                        Text(document.recents.isEmpty ? error : "Couldn’t refresh. Showing saved files.").font(.footnote).foregroundStyle(.secondary).padding(20)
                    }
                    if let error=document.error { Text(error).font(.footnote).foregroundStyle(.secondary).padding(20) }
                }.padding(.top,20)
            }.refreshable { await document.refresh() }
        }
        .overlay(alignment:.topLeading) {
            #if targetEnvironment(simulator) && (DEBUG || PLAIN_TESTING)
            ProcessFrameProbe(ready:true) { openForProcessMeasurement() }.frame(width:1,height:1).allowsHitTesting(false)
            #endif
        }
    }
    private func openForProcessMeasurement() {
        #if targetEnvironment(simulator) && (DEBUG || PLAIN_TESTING)
        guard ProcessTiming.hasDrawn,!processOpened,ProcessInfo.processInfo.environment["PLAIN_PROCESS_OPEN"] == "1",let recent=document.recents.first else { return }
        processOpened=true
        FrameMetrics.beginOpen();Task { await document.open(recent) }
        #endif
    }
    private func reader(_ recent:Recent) -> some View {
        VStack(spacing:0) {
            if !document.editable && document.loaded {
                HStack {
                    Image(systemName:document.offline && !document.macReachable ? "wifi.slash" : "lock")
                    Text(document.readOnlyReason).font(.caption)
                    Spacer()
                    if document.offline { Button("Retry") { Task { await document.verifyCurrent() } } }
                }.foregroundStyle(.secondary).padding(.horizontal,20).padding(.vertical,10)
            }
            if let message=document.error,!document.offline,document.loaded {
                HStack { Text(message).font(.caption);Spacer();Button("Dismiss",systemImage:"xmark") { document.error=nil }.labelStyle(.iconOnly) }.padding(.horizontal,20).padding(.vertical,8).background(.quaternary)
            }
            if let notice=document.notice,document.loaded {
                HStack { Text(notice).font(.caption);Spacer();Button("Dismiss",systemImage:"xmark") { document.notice=nil }.labelStyle(.iconOnly).disabled(document.sending) }.padding(.horizontal,20).padding(.vertical,8).background(.quaternary)
                    .accessibilityElement(children:.combine).accessibilityIdentifier("SendNotice")
            }
            if document.loaded {
            EditorSurface(document:document,onReady:{ view in
                editor=view;selected=view.selectedRange.length > 0
                view.onSelectionChange={ hasSelection in
                    selected=hasSelection
                }
            },onLink:{ destination in
                if destination.hasPrefix("#") { editor?.jump(toAnchor:String(destination.dropFirst())) }
                else if let url=URL(string:destination),["http","https","mailto"].contains(url.scheme ?? "") { UIApplication.shared.open(url) }
                else { leaving { Task { await document.openRelative(destination) } } }
            },onEmbedAction:{ _ in folders=true },onScroll:{ y in
                guard abs(y-scrollAnchor) >= 12 else { return }
                let shrinking=y > scrollAnchor;scrollAnchor=y
                withAnimation(reduceMotion ? .easeInOut(duration:0.2) : .spring(duration:shrinking ? 0.36 : 0.42,bounce:shrinking ? 0 : 0.18)) { compact=shrinking }
            }).id(recent.id).id(document.identity)
            } else if let error=document.error {
                ContentUnavailableView { Label("Couldn't open file",systemImage:"doc.questionmark") } description: {
                    Text(error)
                } actions: { Button("Retry") { Task { await document.verifyCurrent() } } }
            } else { ProgressView().frame(maxWidth:.infinity,maxHeight:.infinity) }
        }
        .background(Color.phoneBackground.ignoresSafeArea(edges:.bottom))
        .overlay(alignment:.bottom) {
            if !selected && !keyboardVisible && editor?.findInteraction?.isFindNavigatorVisible != true {
            Group {
                HStack(alignment:.bottom,spacing:0) {
                    if compact {
                        HStack(spacing:16) {
                            barButton("Contents","list.bullet") { contents=true }.glassEffect(.regular,in:.circle)
                            barButton("Find","magnifyingglass") { editor?.findInteraction?.presentFindNavigator(showingReplace:false) }.glassEffect(.regular,in:.circle)
                        }.frame(height:48)
                    } else {
                        HStack(spacing:6) {
                            barButton("Contents","list.bullet") { contents=true }
                            barButton("Find","magnifyingglass") { editor?.findInteraction?.presentFindNavigator(showingReplace:false) }
                        }.padding(.horizontal,12).frame(height:56).glassEffect(.regular,in:.capsule)
                    }
                    Spacer(minLength:12)
                    if Document.canSendToAgent(recent.source) { sendButton }
                }
            }.transition(.opacity).padding(.horizontal,20).padding(.bottom,8).frame(maxWidth:.infinity,alignment:.leading).frame(height:64,alignment:.bottom)
                .background(alignment:.bottom) { LinearGradient(colors:[Color.phoneBackground.opacity(0),Color.phoneBackground],startPoint:.top,endPoint:.bottom).frame(height:110).allowsHitTesting(false) }
            }
        }
    }
    /// Sends the file's notes to the Claude session that wrote it (saving first), like ⇧⌘D on the Mac.
    private var sendButton: some View {
        Button { Task { await document.sendToAgent() } } label: {
            HStack(spacing:8) {
                if document.sending { ProgressView().frame(width:22,height:19) } else { ClawdMark().frame(width:22,height:19) }
                if !compact { Text("Send").font(.system(size:17,weight:.semibold)) }
            }.padding(.horizontal,compact ? 0 : 18).frame(minWidth:compact ? 48 : nil,minHeight:compact ? 48 : 56)
        }
        .foregroundStyle(.primary).disabled(document.sending)
        .glassEffect(.regular,in:compact ? AnyShape(.circle) : AnyShape(.capsule))
        .accessibilityLabel("Send notes to Claude")
    }
    private func barButton(_ title:String,_ symbol:String,action:@escaping()->Void) -> some View {
        Button(action:action) { Image(systemName:symbol).font(.system(size:22)).frame(minWidth:compact ? 48 : 44,minHeight:compact ? 48 : 44) }.foregroundStyle(.primary).accessibilityLabel(title)
    }
    private func receive(_ request:IncomingFile) {
        if incoming.request === request { incoming.request=nil }
        Task {
            defer { request.finished() }
            do {
                let (source,bytes)=try await document.store.imported(request.url,inPlace:request.inPlace)
                // The copy/bookmark is durable before waiting for Save / Don't Save / Cancel.
                leaving { Task { choices=await document.openImported(source:source,bytes:bytes,name:request.url.lastPathComponent,inPlace:request.inPlace) } }
            } catch { document.error=error.localizedDescription }
        }
    }
    private func leaving(_ action:@escaping()->Void) { if document.dirty { editor?.resignFirstResponder();pending=action;unsaved=true } else { action() } }
    private func save() { if document.conflicts.isEmpty { Task { if await document.save() { let action=pending;pending=nil;action?() } } } else { keepConflicts=true } }
}

private struct EditorSurface: UIViewRepresentable {
    @ObservedObject var document:Document
    var onReady:(PlainPhoneEditor)->Void
    var onLink:(String)->Void
    /// A block offers to choose the note's folder: see EmbedStore.
    var onEmbedAction:(String)->Void
    var onScroll:(CGFloat)->Void
    func makeUIView(context:Context) -> PlainPhoneEditor {
        let view=PlainPhoneEditor()
        view.onStyleTiming={ FrameMetrics.addStyle($0) }
        view.accessibilityIdentifier="document-editor"
        view.isYAML=document.yaml;view.source=document.text;view.isEditable=document.editable;view.readOnlyReason=document.readOnlyReason
        view.noteEditIssue={ [weak document,session=document.identity] original in
            guard let document,document.identity == session,document.loaded,document.text.utf8.elementsEqual(original.utf8)
                else { return "The file changed. Copy your note and reopen it." }
            return document.editable ? nil : document.readOnlyReason
        }
        view.onLink=onLink
        // The pictures, drawings and movies beside the note: asked of the note's own store.
        if !document.yaml {
            view.onEmbed={ [weak document] in document?.embeds?.file($0) ?? .pending }
            view.onEmbedAction=onEmbedAction
            document.embedsChanged={ [weak view] in view?.embedsChanged($0) }
        }
        view.onTextChange={ [weak view,weak document] in if let view { document?.edit(view.source) } }
        view.onSelection={ [weak document,weak coordinator=context.coordinator] selection,top in
            guard coordinator?.restoring == false else { return }
            document?.selection=selection;document?.top=top;document?.persist()
        }
        view.onScroll={ [weak view] y in guard let view,(view.isDragging || view.isDecelerating),y >= 0,y <= max(0,view.contentSize.height-view.bounds.height+view.adjustedContentInset.bottom) else { return };document.top=view.topSourcePosition;document.persist();onScroll(y) }
        context.coordinator.displayedGeneration = -1
        view.onDisplay={ [weak view,weak document,weak coordinator=context.coordinator] in
            guard let document else { return }
            guard let view,Data(view.source.utf8) == Data(document.text.utf8) else { return }
            FrameMetrics.styledFrame(view)
            guard let coordinator,coordinator.displayedGeneration != document.generation else { return }
            coordinator.displayedGeneration=document.generation;document.displayed()
        }
        document.applyEdits={ [weak view] in view?.applySourceEdits($0) }
        DispatchQueue.main.async { onReady(view);view.layoutIfNeeded()
            document.undoManager=view.undoManager
            context.coordinator.restore(view,document:document)
        }
        return view
    }
    func updateUIView(_ view:PlainPhoneEditor,context:Context) {
        document.undoManager=view.undoManager
        view.isEditable=document.editable;view.readOnlyReason=document.readOnlyReason
        if !document.editable,view.isFirstResponder { view.resignFirstResponder() }
        if Data(view.source.utf8) != Data(document.text.utf8) {
            let selection=view.selectedRange,top=view.topSourcePosition
            view.source=document.text;view.layoutIfNeeded()
            view.selectedRange=NSRange(location:min(selection.location,view.source.utf16.count),length:0)
            if let p=view.position(from:view.beginningOfDocument,offset:min(top,view.source.utf16.count)) { let rect=view.caretRect(for:p);view.setContentOffset(CGPoint(x:0,y:max(-view.adjustedContentInset.top,rect.minY-view.textContainerInset.top)),animated:false) }
        }
        view.setConflicts(document.conflicts.enumerated().map { index,value in Conflict(id:index,range:NSRange(location:value.location,length:value.length),theirs:value.theirs) }) { index,take in document.resolve(index,takeMac:take) }
        if let anchor=document.pendingAnchor,document.verified {
            view.jump(toAnchor:anchor);document.pendingAnchor=nil
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    @MainActor
    final class Coordinator {
        var displayedGeneration = -1
        var restoring=true
        func restore(_ view:PlainPhoneEditor,document:Document) {
            restoring=true;defer { restoring=false }
            let selection=document.selection,top=document.top
            view.selectedRange=NSRange(location:min(selection,view.source.utf16.count),length:0)
            if let p=view.position(from:view.beginningOfDocument,offset:min(top,view.source.utf16.count)) { let rect=view.caretRect(for:p);view.setContentOffset(CGPoint(x:0,y:max(-view.adjustedContentInset.top,rect.minY-view.textContainerInset.top)),animated:false) }
        }
    }
}

private struct FilePicker: UIViewControllerRepresentable {
    /// Set to choose a folder instead of a file: the picker opens on this one.
    var folder:URL??=nil
    var selected:(URL)->Void
    func makeCoordinator() -> Coordinator { Coordinator(selected) }
    func makeUIViewController(context:Context) -> UIDocumentPickerViewController {
        let types=folder != nil ? [UTType.folder] : [UTType(filenameExtension:"md"),UTType(filenameExtension:"markdown"),UTType(filenameExtension:"yml"),UTType(filenameExtension:"yaml")].compactMap { $0 }
        let picker=UIDocumentPickerViewController(forOpeningContentTypes:types,asCopy:false);picker.delegate=context.coordinator
        if let folder,let folder { picker.directoryURL=folder }
        return picker
    }
    func updateUIViewController(_ controller:UIDocumentPickerViewController,context:Context) {}
    final class Coordinator:NSObject,UIDocumentPickerDelegate {
        let selected:(URL)->Void
        init(_ selected:@escaping(URL)->Void) { self.selected=selected }
        func documentPicker(_ controller:UIDocumentPickerViewController,didPickDocumentsAt urls:[URL]) { if let url=urls.first { selected(url) } }
    }
}
private struct ShareFile: UIViewControllerRepresentable, Identifiable {
    let id=UUID()
    let bytes:Data
    let name:String
    func makeUIViewController(context:Context) -> UIActivityViewController {
        let folder=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let file=folder.appending(path:name);try? bytes.write(to:file)
        let controller=UIActivityViewController(activityItems:[file],applicationActivities:nil)
        controller.completionWithItemsHandler={ _,_,_,_ in try? FileManager.default.removeItem(at:folder) }
        return controller
    }
    func updateUIViewController(_ controller:UIActivityViewController,context:Context) {}
}
private struct MacSettings: View {
    @ObservedObject var document:Document
    @Environment(\.dismiss) private var dismiss
    @State private var name=""
    @State private var address=""
    @State private var token=""
    @State private var adding=false
    @State private var error:String?
    var body:some View {
        NavigationStack {
            Form {
                if !document.macs.isEmpty { Section("Macs") { ForEach(document.macs) { mac in VStack(alignment:.leading) { Text(mac.name);Text(mac.address).font(.caption).foregroundStyle(.secondary) } }
                    .onDelete { rows in for mac in rows.map({ document.macs[$0] }) { Task { await document.removeMac(mac) } } } } }
                Section("Add a Mac") {
                    TextField("Name",text:$name)
                    TextField("HTTPS tailnet address",text:$address).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Pairing token",text:$token).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button(adding ? "Connecting…" : "Add Mac") { adding=true;Task { do { try await document.addMac(PairedMac(name:name.trimmingCharacters(in:.whitespacesAndNewlines),address:address.trimmingCharacters(in:.whitespacesAndNewlines),token:token.trimmingCharacters(in:.whitespacesAndNewlines)));dismiss() } catch { self.error=error.localizedDescription };adding=false } }.buttonStyle(.borderedProminent).frame(maxWidth:.infinity).disabled(adding || [name,address,token].contains { $0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty })
                }
                if let error { Text(error).foregroundStyle(.red) }
            }.navigationTitle("Settings").toolbar { ToolbarItem(placement:.confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

/// Claude Code's mascot on the grid the Mac draws it on (PlainKit's Clawd.swift): 14 wide, 12 high.
private struct ClawdMark: View {
    var body: some View {
        Canvas { context,size in
            let unit=min(size.width/14,size.height/12),left=(size.width-14*unit)/2,top=(size.height-12*unit)/2
            func cell(_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ h:CGFloat) -> Path { Path(CGRect(x:left+x*unit,y:top+y*unit,width:w*unit,height:h*unit)) }
            let orange=Color(red:0.851,green:0.467,blue:0.341),eyes=Color(red:0.114,green:0.114,blue:0.122)
            for x in [CGFloat(3),5,8,10] { context.fill(cell(x,8,1,3),with:.color(orange)) }
            context.fill(cell(2,1,10,7),with:.color(orange))
            context.fill(cell(0,4,2,2),with:.color(orange))
            context.fill(cell(12,4,2,2),with:.color(orange))
            context.fill(cell(4,3,1,2),with:.color(eyes))
            context.fill(cell(9,3,1,2),with:.color(eyes))
        }.accessibilityHidden(true)
    }
}

private extension Color {
    static var phoneBackground:Color { Color(uiColor:UIColor { $0.userInterfaceStyle == .dark ? UIColor(red:21/255,green:29/255,blue:45/255,alpha:1) : .white }) }
}
