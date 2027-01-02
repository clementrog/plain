import Foundation
import Combine
import PlainKit

@MainActor
final class Document: ObservableObject {
    @Published var text=""
    @Published var current:Recent? {
        didSet {
            guard current?.source != oldValue?.source else { return }
            embeds?.close()
            embeds=current.map { EmbedStore(source:$0.source,mac:mac(for:$0.source),client:client,store:store) }
            embeds?.changed={ [weak self] in self?.embedsChanged?($0) }
            embeds?.lostMac={ [weak self] in self?.macReachable=false }
            macReachable=true
        }
    }
    /// The pictures, drawings and movies beside the open note. One for each note, gone with it.
    private(set) var embeds:EmbedStore?
    /// The editor of the open note, told which embeds to ask for again.
    var embedsChanged:(([String])->Void)?
    /// False from a request that never reached the Mac until one does: movies played from the Mac
    /// say so meanwhile. A file can also fail verification while the Mac is reachable.
    @Published private(set) var macReachable=true
    private func reached(_ error:Error?) {
        guard case .mac=current?.source else { return }
        if let error { if BridgeClient.unreachable(error) { macReachable=false;embeds?.lost() } }
        else if !macReachable { macReachable=true;embeds?.reached();embeds?.recheck() }
    }
    /// The folder he chose for the note from Files that is open: kept, so the files beside the note show.
    func grantFolder(_ url:URL) async {
        guard let current,let embeds else { return }
        do {
            // Kept only when it holds the note. The store then opens it, once, and closes it with the note.
            if try await store.grant(url,holding:current.source) { embeds.folderChosen() }
            else { error="Choose the folder that holds this note." }
        } catch { self.error=error.localizedDescription }
    }
    @Published var recents:[Recent]=[]
    @Published var macs:[PairedMac]=[]
    @Published var offline=false
    @Published var verified=false
    @Published var loaded=false
    @Published var busy=false
    @Published var error:String?
    @Published var recentsError:String?
    @Published var conflicts:[SavedConflict]=[]
    /// The last Send to Agent's outcome, in one line.
    @Published var notice:String?
    @Published var sending=false
    /// A send that ended without a sure answer: the next tap on the same file and version retries with its id,
    /// and the Mac answers what it did the first time instead of sending again.
    struct PendingSend: Equatable { let id:String;let key:String;let hash:String }
    private(set) var pendingSend:PendingSend?
    var base=Data()
    var hash=""
    var modified:Double=0
    var bom=false
    var selection=0
    var top=0
    private(set) var generation=0
    private(set) var identity=UUID()
    private var checking:UUID?
    var pendingAnchor:String?
    private var readTask:Task<Void,Never>?
    private var pollTask:Task<Void,Never>?
    private var persisting:Task<Void,Never>?
    let store:FileStore
    let client:BridgeClient
    weak var undoManager:UndoManager?
    var applyEdits:(([LineMerge.Edit])->Void)?
    var bytes:Data { (bom ? Data([0xEF,0xBB,0xBF]) : Data())+Data(text.utf8) }
    var bytesWithoutNotes:Data? {
        guard loaded,!yaml,let clean=PlainPhoneEditor.withoutNotes(in:text) else { return nil }
        return (bom ? Data([0xEF,0xBB,0xBF]) : Data())+Data(clean.utf8)
    }
    var dirty:Bool { !conflicts.isEmpty || bytes != base }
    var editable:Bool { verified && !offline }
    var readOnlyReason:String {
        if !offline { return "Read-only: checking the saved copy" }
        if case .mac=current?.source,!macReachable { return "Read-only: Mac offline" }
        return "Read-only: "+(error ?? "Couldn't verify this file.")
    }
    var yaml:Bool { ["yml","yaml"].contains(URL(fileURLWithPath:current?.source.path ?? "").pathExtension.lowercased()) }
    init(store:FileStore=FileStore(),client:BridgeClient=BridgeClient()) { self.store=store;self.client=client;EmbedStore.sweep() }
    func start(restored:()->Void = {}) async {
        #if DEBUG || PLAIN_TESTING
        if let path=ProcessInfo.processInfo.environment["PLAIN_TEST_BRIDGE_PATH"] {
            // Each run starts with nothing kept, so what a screen shows does not hang on an earlier run.
            try? FileManager.default.removeItem(at:KeptFiles.standard.root)
            // "name|port|token" for each Mac of the run, or the fixture's bridge.
            macs=ProcessInfo.processInfo.environment["PLAIN_TEST_MACS"].map { $0.split(separator:",").map { let parts=$0.components(separatedBy:"|");return PairedMac(id:parts[0],name:parts[0],address:"http://127.0.0.1:"+parts[1],token:parts[2]) } }
                ?? [PairedMac(id:"fixture",name:"Test Mac",address:"http://127.0.0.1:7494",token:"plain-fixture-token")]
            await refresh()
            let screen=ProcessInfo.processInfo.environment["PLAIN_TEST_SCREEN"] ?? ""
            if screen.hasPrefix("embeds-files") || screen.hasPrefix("embeds-copy") {
                // The note with embeds and what is beside it, in a folder of the phone's own, handed
                // over as Files would: in place, or as a copy that comes alone.
                let from=URL(fileURLWithPath:path).deletingLastPathComponent(),folder=FileManager.default.temporaryDirectory.appending(path:"files-embeds")
                try? FileManager.default.removeItem(at:folder)
                do {
                    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
                    for name in ["embeds.md","flow.excalidraw","hills@2x.png","walk.mov"] { try FileManager.default.copyItem(at:from.appending(path:name),to:folder.appending(path:name)) }
                    // A copy that is the same as a note on the Mac opens that note: this one differs.
                    if screen.hasPrefix("embeds-copy") { try (Data(contentsOf:folder.appending(path:"embeds.md"))+Data("\nSent from another app.\n".utf8)).write(to:folder.appending(path:"embeds.md")) }
                    IncomingFiles.shared.receive(folder.appending(path:"embeds.md"),inPlace:screen.hasPrefix("embeds-files"))
                } catch { self.error=error.localizedDescription }
            } else if screen.hasPrefix("embeds") {
                let note=URL(fileURLWithPath:path).deletingLastPathComponent().appending(path:"embeds.md").path
                await open(Recent(source:.mac(id:"fixture",path:note),name:"embeds.md",place:"Test Mac › projects",modified:Date().timeIntervalSince1970))
            } else if ProcessInfo.processInfo.environment["PLAIN_TEST_SCREEN"]?.hasPrefix("recents") != true {
                if ProcessInfo.processInfo.environment["PLAIN_TEST_SCREEN"] == "files" {
                    // Exercise the same incoming in-place path as Files, using synthetic bytes.
                    do {
                        let fresh=try await client.read(macs[0],path:path)
                        let url=FileManager.default.temporaryDirectory.appending(path:"files-note.md")
                        try fresh.bytes.write(to:url,options:.atomic)
                        IncomingFiles.shared.receive(url,inPlace:true)
                    } catch { self.error=error.localizedDescription }
                } else {
                await open(Recent(source:.mac(id:"fixture",path:path),name:"plan.md",place:"Test Mac › projects",modified:Date().timeIntervalSince1970))
                }
                if ProcessInfo.processInfo.environment["PLAIN_TEST_SCREEN"]?.hasPrefix("conflict") == true {
                    let line=(text as NSString).range(of:"- Ask for notes")
                    conflicts=[SavedConflict(location:line.location,length:line.length,yours:"- Ask for notes",theirs:"- Ask for notes by Monday")]
                }
                if ProcessInfo.processInfo.environment["PLAIN_TEST_SCREEN"] == "offline" { offline=true;verified=false;macReachable=false;stopPolling() }
            }
            restored();return
        }
        #endif
        do {
            macs=try await Task.detached { try Keychain.load() }.value
            // The pictures kept from a Mac go with it.
            let paired=macs.map(\.id)
            Task.detached(priority:.utility) { KeptFiles.standard.prune(keeping:paired) }
        } catch { self.error=error.localizedDescription }
        recents=await store.recents()
        if let recovery=await store.recovery() {
            current=recovery.recent;base=recovery.base;hash=recovery.hash;modified=recovery.modified
            selection=recovery.selection;top=recovery.top;conflicts=recovery.conflicts
            if let raw=try? RawText(recovery.draft) { text=raw.text;bom=raw.bom;loaded=true }
            offline=false;verified=false
        }
        restored()
        if current != nil { await verifyCurrent();startPolling() }
        await refresh()
    }
    func refresh() async {
        recentsError=nil
        for mac in macs { await refresh(mac) }
    }
    private func refresh(_ mac:PairedMac) async {
        do {
            let incoming=try await client.recents(mac).map { Recent(source:.mac(id:mac.id,path:$0.path),name:$0.name,place:mac.name+" › "+$0.place,modified:$0.modified) }
            // Removed while it was asked: its files stay gone.
            guard macs.contains(where:{ $0.id == mac.id }) else { return }
            recents.removeAll { if case .mac(let id,_)=$0.source { return id == mac.id };return false }
            recents += incoming
        } catch { recentsError=error.localizedDescription }
        recents.sort { $0.modified > $1.modified }
        try? await store.recents(recents)
    }

    // MARK: The Macs in Settings

    /// What each Mac last answered since Settings opened. None while it is asked.
    @Published private(set) var macStates:[String:MacState]=[:]
    private var questions=0
    private var answered:[String:Int]=[:]
    func checkMacs() {
        macStates=[:]
        for mac in macs { Task { await check(mac) } }
    }
    func check(_ mac:PairedMac) async {
        questions += 1
        let question=questions,state=await client.state(mac)
        // A question he gave up by leaving the screen has no answer. One to an earlier question, or about a
        // code since replaced, says nothing of now.
        guard !Task.isCancelled,macs.contains(mac),question > answered[mac.id] ?? 0 else { return }
        answered[mac.id]=question;macStates[mac.id]=state
    }
    func checkAgain(_ mac:PairedMac) { macStates[mac.id]=nil;Task { await check(mac) } }

    /// Adds the Mac a code is from, once it answers to it, and lists its files. `known`: the Mac whose new
    /// code this is. A Mac that is already here keeps its place, its name and its files, and gets the code.
    /// Says why not, with nothing kept, or nil when it is done or no longer wanted.
    func pair(_ code:PairingCode,for known:PairedMac?=nil) async -> PairingFailure? {
        var mac=PairedMac(name:code.name,address:code.address,token:code.token)
        if let known,known.host != mac.host { return .otherMac(wanted:known.name) }
        questions += 1
        let question=questions,state=await client.state(mac)
        guard !Task.isCancelled else { return nil }
        switch state {
        case .needsNewCode: return .oldCode(name:known?.name ?? code.name)
        case .unreachable: return .noAnswer(name:known?.name ?? code.name)
        case .connected: break
        }
        var updated=macs
        if let index=updated.firstIndex(where:{ $0.host == mac.host }) {
            mac.id=updated[index].id;mac.name=updated[index].name;updated[index]=mac
        } else { updated.append(mac) }
        do { try Keychain.save(updated) } catch { return .notKept }
        macs=updated;answered[mac.id]=question;macStates[mac.id]=state
        // The note that is open may have been turned away with the old code.
        if case .mac(let id,_)=current?.source,id == mac.id { embeds?.macPaired(mac);await verifyCurrent() }
        recentsError=nil
        // Its files are listed even if he closes the screen now.
        await Task { await refresh(mac) }.value
        return nil
    }
    /// He removes a Mac in Settings: it is no longer paired, its notes leave the list, and every
    /// picture kept from it is deleted. An open note from it stays, read only, its embeds saying so.
    func removeMac(_ mac:PairedMac) async {
        let updated=macs.filter { $0.id != mac.id }
        do { try Keychain.save(updated) } catch { self.error=error.localizedDescription;return }
        macs=updated
        if case .mac(let id,_)=current?.source,id == mac.id {
            embeds?.macRemoved()
            verified=false;offline=true;error="Add this Mac again in Settings."
        }
        let id=mac.id
        await Task.detached(priority:.utility) { KeptFiles.standard.drop(mac:id) }.value
        recents.removeAll { if case .mac(let other,_)=$0.source { return other == id };return false }
        try? await store.recents(recents)
    }
    func open(_ recent:Recent) async {
        FrameMetrics.event("open")
        guard current == nil || !dirty else { return }
        let before=generation
        stopPolling();identity=UUID()
        let session=identity
        // Reserve the open while the cache actor is suspended. Foreground verification must
        // not claim a read of either no file or the previous file under the new identity.
        checking=session
        let cacheBegan=ProcessInfo.processInfo.systemUptime
        let cached=await store.cached(recent.source)
        FrameMetrics.event("cache_lookup_done")
        FrameMetrics.cached((ProcessInfo.processInfo.systemUptime-cacheBegan)*1000,hit:cached != nil)
        guard identity == session else { return }
        checking=nil
        // The old editor is still live while the cache is read.
        guard generation == before else { startPolling();return }
        // Do not construct an empty reader while the cache lookup is suspended.
        generation += 1;loaded=false;pendingAnchor=nil;error=nil
        current=recent;text="";bom=false;base=Data();hash="";conflicts=[];selection=0;top=0;verified=false;offline=false;notice=nil
        if let cached {
            adopt(cached.bytes,hash:cached.hash,modified:cached.modified)
        }
        await verifyCurrent()
        if identity == session { startPolling() }
    }
    private func mac(for source:FileSource) -> PairedMac? {
        guard case .mac(let id,_)=source else { return nil };return macs.first { $0.id == id }
    }
    private func adopt(_ bytes:Data,hash:String,modified:Double) {
        guard let raw=try? RawText(bytes) else { error="This file is not UTF-8.";return }
        text=raw.text;bom=raw.bom;base=bytes;loaded=true;self.hash=hash;self.modified=modified;generation += 1
        FrameMetrics.event("text_set")
    }
    func edit(_ value:String) {
        guard Data(value.utf8) != Data(text.utf8) else { return }
        let old=Array(text.utf16),new=Array(value.utf16)
        var start=0
        while start < min(old.count,new.count),old[start] == new[start] { start += 1 }
        var end=0
        while end < min(old.count-start,new.count-start),old[old.count-1-end] == new[new.count-1-end] { end += 1 }
        let replaced=NSRange(location:start,length:old.count-start-end),delta=new.count-old.count
        for i in conflicts.indices {
            var c=conflicts[i]
            if NSMaxRange(replaced) <= c.location { c.location += delta }
            else if replaced.location < c.location+c.length { let finish=max(c.location+c.length+delta,start+new.count-old.count+replaced.length);c.location=min(c.location,start);c.length=max(0,finish-c.location) }
            conflicts[i]=c
        }
        text=value;generation += 1;persist()
    }
    func displayed() {
        guard let current,loaded else { return }
        let shown=bytes
        Task { try? await store.seen(shown,source:current.source) }
        persist()
    }
    func persist() {
        guard let current else { return }
        let recovery=Recovery(recent:current,base:base,draft:bytes,hash:hash,modified:modified,conflicts:conflicts,selection:selection,top:top)
        persisting?.cancel()
        persisting=Task { if !Task.isCancelled { do { try await store.recovery(recovery) } catch { self.error=error.localizedDescription } } }
    }
    func flush() async { persist();await persisting?.value }
    func verifyCurrent() async {
        // Foreground activation can arrive while open is awaiting its cache. A no-file task
        // must not claim this identity and make the real open skip its first read.
        guard current != nil else { FrameMetrics.event("verify_no_current");return }
        let checkingIdentity=identity
        if checking == checkingIdentity {
            FrameMetrics.event("verify_coalesced")
            await readTask?.value
            return
        }
        checking=checkingIdentity;defer { if checking == checkingIdentity { checking=nil;readTask=nil } }
        let task=Task { await readCurrent() };readTask=task
        await task.value
    }
    private func readCurrent() async {
        guard let recent=current else { FrameMetrics.event("read_no_current");return }
        let key=recent.id,token=generation,previousHash=hash,session=identity
        do {
            let remote:RemoteFile
            if let mac=mac(for:recent.source) {
                let initialRead = !loaded,readBegan=ProcessInfo.processInfo.systemUptime
                remote=try await client.read(mac,path:recent.source.path)
                if initialRead { FrameMetrics.addRead((ProcessInfo.processInfo.systemUptime-readBegan)*1000) }
            }
            else if case .mac=recent.source { throw BridgeFailure.message("Add this Mac again in Settings.") }
            else { let bytes=try await store.read(recent.source);remote=RemoteFile(bytes:bytes,hash:BridgeClient.hash(bytes),modified:try await store.modificationDate(recent.source)) }
            guard !Task.isCancelled,current?.id == key,identity == session,generation == token,hash == previousHash else { FrameMetrics.event("read_discarded cancelled=\(Task.isCancelled) generation=\(generation)/\(token) hash=\(hash == previousHash) session=\(identity == session)");return }
            reached(nil)
            if offline { error=nil }
            if dirty {
                if remote.bytes != base && !merge(remote) {
                    // A recovered conflict without a known position must be decided first.
                    // Keep the old hash so a save cannot overwrite the newer Mac version.
                    verified=true;offline=false;return
                }
            }
            else if !loaded || remote.bytes != base { adopt(remote.bytes,hash:remote.hash,modified:remote.modified) }
            hash=remote.hash;modified=remote.modified;verified=true;offline=false
            if case .mac(let id,_)=recent.source,let path=remote.path,path != recent.source.path {
                recents.removeAll { $0.id == recent.id }
                current=Recent(source:.mac(id:id,path:path),name:URL(fileURLWithPath:path).lastPathComponent,place:recent.place,modified:remote.modified)
            }
            updateRecent(modified:remote.modified)
            try await store.cache(CachedFile(bytes:remote.bytes,hash:remote.hash,modified:remote.modified),source:current?.source ?? recent.source)
            persist()
        } catch { guard !Task.isCancelled,current?.id == key,identity == session,generation == token else { return };reached(error);offline=true;verified=false;self.error=error.localizedDescription;persist() }
    }
    func pollOnce() async {
        FrameMetrics.event("poll_tick")
        // With unsaved edits the Mac is still asked whether it answers, never for its text.
        guard let recent=current,(!dirty || offline || !macReachable),let mac=mac(for:recent.source),!busy,checking != identity else { return }
        let checkingIdentity=identity
        checking=checkingIdentity;defer { if checking == checkingIdentity { checking=nil } }
        let key=recent.id,token=generation,previousHash=hash,session=identity
        do {
            let version=try await client.version(mac,path:recent.source.path)
            guard !Task.isCancelled,current?.id == key,identity == session,generation == token,hash == previousHash else { return }
            reached(nil)
            guard !dirty || offline else { return }
            if version.hash != hash || offline { await readCurrent() }
        } catch { guard !Task.isCancelled,current?.id == key,identity == session,generation == token else { return };reached(error);offline=true;verified=false;self.error=error.localizedDescription;persist() }
    }
    func startPolling() {
        pollTask?.cancel()
        guard current != nil else { return }
        pollTask=Task { while !Task.isCancelled { do { try await Task.sleep(for:.seconds(3)) } catch { return };if !Task.isCancelled { await pollOnce() } } }
    }
    func stopPolling() { FrameMetrics.event("stop_polling");pollTask?.cancel();pollTask=nil;readTask?.cancel();readTask=nil }
    @discardableResult
    func save(keepingMine:Bool=false) async -> Bool {
        guard let recent=current,editable,!busy,conflicts.isEmpty || keepingMine else { return false }
        let sent=bytes,token=generation,expected=hash,key=recent.id,session=identity
        busy=true;defer { busy=false }
        do {
            let version:RemoteVersion
            if let mac=mac(for:recent.source) { version=try await client.write(mac,path:recent.source.path,bytes:sent,hash:expected);if current?.id == key,identity == session { reached(nil) } }
            else {
                switch try await store.write(sent,source:recent.source,base:base) {
                case .saved: version=RemoteVersion(hash:BridgeClient.hash(sent),modified:Date().timeIntervalSince1970)
                case .changed(let bytes): throw BridgeFailure.conflict(RemoteFile(bytes:bytes,hash:BridgeClient.hash(bytes),modified:Date().timeIntervalSince1970))
                }
            }
            guard current?.id == key,identity == session else { return false }
            base=sent;hash=version.hash;modified=version.modified
            updateRecent(modified:version.modified)
            if generation == token { conflicts=[] }
            try await store.cache(CachedFile(bytes:sent,hash:hash,modified:modified),source:recent.source)
            persist();return !dirty
        } catch BridgeFailure.conflict(let fresh) {
            guard current?.id == key,identity == session else { return false };merge(fresh);persist();return false
        } catch { guard current?.id == key,identity == session else { return false };reached(error);self.error=error.localizedDescription;offline=true;verified=false;persist();return false }
    }
    /// Send to Agent is the Mac's: only a file from a Mac has it, never one from Files or a copy on the phone.
    static func canSendToAgent(_ source:FileSource) -> Bool { if case .mac=source { return true };return false }
    static func sendID(pending:PendingSend?,key:String,hash:String,new:()->String) -> String {
        if let pending,pending.key == key,pending.hash == hash { return pending.id };return new()
    }
    /// As ⇧⌘D on the Mac: saves first, then the Mac's Plain sends the file as saved to the session that wrote it.
    func sendToAgent() async {
        guard let recent=current,Self.canSendToAgent(recent.source),!sending else { return }
        sending=true;defer { sending=false }
        let key=recent.id
        func show(_ words:String) { if current?.id == key { notice=words } }
        guard conflicts.isEmpty else { return show("Conflicts are still open. Nothing sent.") }
        guard let mac=mac(for:recent.source) else { return show("Add this Mac again in Settings. Nothing sent.") }
        guard editable else { return show(!macReachable ? "The Mac is offline. Nothing sent." : "The file is not checked with the Mac yet. Nothing sent.") }
        if dirty { guard await save(),current?.id == key else { return show("Not saved, so nothing sent.") } }
        let saved=hash,id=Self.sendID(pending:pendingSend,key:key,hash:saved) { UUID().uuidString }
        show("Sending…")
        do {
            let answer=try await client.send(mac,path:recent.source.path,hash:saved,id:id)
            if current?.id == key { reached(nil) }
            pendingSend=answer.uncertain == true ? PendingSend(id:id,key:key,hash:saved) : nil
            show(answer.outcome == "sent" ? [answer.words,answer.detail ?? ""].filter { !$0.isEmpty }.joined(separator:" · ") : answer.words)
        } catch let error as URLError where [.cannotConnectToHost,.cannotFindHost,.dnsLookupFailed,.notConnectedToInternet].contains(error.code) {
            if current?.id == key { reached(error) }
            show("Couldn't reach the Mac. Nothing sent.")
        } catch BridgeFailure.message(let words) {
            show(words)
        } catch {
            // What plays from the Mac says so when the Mac did not answer.
            if current?.id == key { reached(error) }
            // The request may have reached the Mac: the next tap asks for that answer, never a second send.
            pendingSend=PendingSend(id:id,key:key,hash:saved)
            show("The Mac did not answer: the session may have got it. Look there before you send again.")
        }
    }
    /// As on the Mac, put each undecided passage back as it was before either side edited it.
    /// Use the saved positions in the Mac file, even if typing has moved the phone's lines.
    private func mergeBase(_ previous:String) -> String? {
        guard !conflicts.isEmpty else { return previous }
        var lines=LineMerge.lines(previous)
        for conflict in conflicts.reversed() {
            guard let range=conflict.theirLines,let original=conflict.base,
                  range.lowerBound >= 0,range.upperBound <= lines.count,
                  lines[range].elementsEqual(LineMerge.lines(conflict.theirs)) else { return nil }
            lines.replaceSubrange(range,with:LineMerge.lines(original))
        }
        return String(decoding:Array(lines.joined()),as:UTF16.self)
    }
    @discardableResult
    private func merge(_ remote:RemoteFile) -> Bool {
        guard let old=try? RawText(base),let theirs=try? RawText(remote.bytes) else { error="This file is not UTF-8.";return false }
        guard let common=mergeBase(old.text) else { error="Resolve the earlier conflicts before merging the latest changes.";return false }
        let oldConflicts=conflicts
        let result=LineMerge.result(base:common,mine:text,theirs:theirs.text,yaml:yaml)
        var merged=text as NSString
        for edit in result.edits.reversed() { merged=merged.replacingCharacters(in:edit.range,with:edit.text) as NSString }
        text=merged as String
        conflicts=result.conflicts.map { SavedConflict(location:$0.range.location,length:$0.range.length,yours:merged.substring(with:$0.range),theirs:$0.theirs,base:$0.base,theirLines:$0.theirLines) }
        base=remote.bytes;hash=remote.hash;modified=remote.modified;generation += 1
        undoManager?.beginUndoGrouping()
        registerConflictUndo(oldConflicts)
        applyEdits?(result.edits)
        undoManager?.endUndoGrouping()
        error=conflicts.isEmpty ? "The Mac changed. Review the merged text, then Save again." : "Both versions are kept. Resolve the overlapping lines before saving."
        return true
    }
    func resolve(_ index:Int,takeMac:Bool) {
        guard conflicts.indices.contains(index) else { return }
        undoManager?.beginUndoGrouping()
        defer { undoManager?.endUndoGrouping() }
        registerConflictUndo(conflicts)
        let conflict=conflicts.remove(at:index)
        if takeMac {
            let range=NSRange(location:conflict.location,length:conflict.length)
            let value=(text as NSString).replacingCharacters(in:range,with:conflict.theirs)
            edit(value);applyEdits?([(range,conflict.theirs)])
        }
        generation += 1;persist()
    }
    private func registerConflictUndo(_ old:[SavedConflict]) {
        undoManager?.registerUndo(withTarget:self) { document in
            MainActor.assumeIsolated {
                document.registerConflictUndo(document.conflicts)
                document.conflicts=old;document.persist()
            }
        }
    }
    func discard() async {
        if let raw=try? RawText(base) { text=raw.text;bom=raw.bom };conflicts=[];generation += 1
        current=nil;identity=UUID();stopPolling();persisting?.cancel();await persisting?.value;try? await store.recovery(nil)
    }
    func close() async { current=nil;identity=UUID();stopPolling();persisting?.cancel();await persisting?.value;try? await store.recovery(nil) }
    private func updateRecent(modified:Double) {
        guard var recent=current else { return };recent.modified=modified;current=recent
        if let index=recents.firstIndex(where:{ $0.id == recent.id }) { recents[index]=recent }
        else { recents.append(recent) }
        recents.sort { $0.modified > $1.modified }
        let snapshot=recents
        Task { try? await store.recents(snapshot) }
    }
    func openRelative(_ destination:String) async {
        guard let current else { return }
        let parts=destination.split(separator:"#",maxSplits:1,omittingEmptySubsequences:false)
        var name=String(parts[0])
        // Decode nested escapes before checking the path, never after it has been approved.
        while let decoded=name.removingPercentEncoding,decoded != name { name=decoded }
        let refused="Open a Markdown or YAML file in this note's folder."
        guard !name.isEmpty,!name.hasPrefix("/"),!name.hasPrefix("~"),!name.contains("\0"),
              URLComponents(string:name)?.scheme == nil,!name.split(separator:"/").contains("..") else {
            error=refused;return
        }
        var folder=URL(fileURLWithPath:current.source.path).deletingLastPathComponent().standardizedFileURL
        var url=folder.appending(path:name).standardizedFileURL
        let extensions=["md","markdown","yml","yaml"]
        guard url.path.hasPrefix(folder.path+"/"),extensions.contains(url.pathExtension.lowercased()) else {
            error=refused;return
        }
        if case .mac=current.source {
            // Only the bridge can resolve a Mac's symlinks. Do not inspect that path on the phone.
        } else {
            folder=folder.resolvingSymlinksInPath()
            url=url.resolvingSymlinksInPath()
            guard url.path.hasPrefix(folder.path+"/"),extensions.contains(url.pathExtension.lowercased()) else {
                error=refused;return
            }
        }
        if case .mac(let id,_)=current.source {
            await open(Recent(source:.mac(id:id,path:url.path),name:url.lastPathComponent,place:current.place,modified:0))
        } else { _=await importURL(url,inPlace:true) }
        pendingAnchor=parts.count > 1 ? String(parts[1]).removingPercentEncoding : nil
        objectWillChange.send()
    }
    func importURL(_ url:URL,inPlace:Bool) async -> [Recent] {
        do {
            let (source,bytes)=try await store.imported(url,inPlace:inPlace)
            return await openImported(source:source,bytes:bytes,name:url.lastPathComponent,inPlace:inPlace)
        } catch { self.error=error.localizedDescription;return [] }
    }
    func openImported(source:FileSource,bytes:Data,name:String,inPlace:Bool) async -> [Recent] {
        let session=identity,before=generation
        do {
            let modified=try await store.modificationDate(source)
            let place=inPlace ? try await store.place(source) : "On My iPhone › Plain"
            let local=Recent(source:source,name:name,place:place,modified:modified)
            var matches:[Recent]=[]
            if !inPlace {
                for candidate in recents where candidate.name == local.name {
                    guard let mac=mac(for:candidate.source) else { continue }
                    if let fresh=try? await client.read(mac,path:candidate.source.path),BridgeClient.hash(fresh.bytes) == BridgeClient.hash(bytes) { matches.append(candidate) }
                }
            }
            if matches.count != 1 {
                recents.removeAll { $0.id == local.id };recents.append(local);recents.sort { $0.modified > $1.modified };try await store.recents(recents)
            }
            // Looking for the same copy on a Mac can take seconds. Never switch away
            // from a different note or from typing that arrived after the Save prompt.
            guard identity == session,generation == before else { return [] }
            if matches.count > 1 { return matches+[local] }
            await open(matches.first ?? local);return []
        } catch { self.error=error.localizedDescription;return [] }
    }
}
