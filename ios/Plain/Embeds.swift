import Foundation
import AVFoundation
import UniformTypeIdentifiers
import CryptoKit
import PlainKit

/// The pictures, drawings and movies beside one open note: where each is found, and what the
/// editor is told of it. The editor asks while it lays out its text and is answered at once,
/// `.pending` for a file still on its way, then told which files came.
///
/// A note from a Mac gets them through the bridge, read only. A picture or drawing that came
/// whole is kept (`KeptFiles`): the next open shows it at once, then asks the Mac whether it is
/// still that version. A movie is never kept. A note from Files reads them in its own folder,
/// once he has let Plain read that folder. A copy on the phone came alone.
@MainActor
final class EmbedStore {
    static let unreachable="Mac not reachable"
    static let unavailable="File unavailable on this iPhone"
    static let chooseFolder="Choose Folder…"
    private enum Entry {
        /// A picture or drawing, as a temporary file on the phone.
        case still(URL,stamp:String)
        /// A movie, played piece by piece from where it is: the Mac, or its file, kept open.
        case stream(AVURLAsset,stamp:String)
        /// Nothing to show. `again` when asking later may find it.
        case none(EmbedFile,again:Bool)

        var stamp:String? {
            switch self { case .still(_,let stamp),.stream(_,let stamp):return stamp;case .none:return nil }
        }
    }
    let source:FileSource
    private var mac:PairedMac?
    private let client:BridgeClient
    private let store:FileStore
    private let kept:KeptFiles
    /// These files came, changed or went: the editor asks for each again.
    var changed:([String])->Void={ _ in }
    /// A request never reached the Mac.
    var lostMac:()->Void={}
    private var entries:[String:Entry]=[:]
    private var loading:[String:Task<Void,Never>]=[:]
    private var reachable=true
    private var closed=false
    private let temporary=FileManager.default.temporaryDirectory.appending(path:"plain-embeds-"+UUID().uuidString)
    private var count=0
    /// The folder of a note from Files, once looked for: nil when Plain may not read it.
    private var folder:FileStore.NoteFolder?
    private var lookedForFolder=false
    private var waiting:Set<String>=[]

    init(source:FileSource,mac:PairedMac?,client:BridgeClient,store:FileStore,kept:KeptFiles = .standard) {
        self.source=source;self.mac=mac;self.client=client;self.store=store;self.kept=kept
        if case .files=source { findFolder() } else { lookedForFolder=true }
    }

    /// What the editor is told of the file an embed names, as written in the note.
    func file(_ destination:String) -> EmbedFile {
        guard lookedForFolder else { waiting.insert(destination);return .pending }
        if entries[destination] == nil,loading[destination] == nil { load(destination,known:nil) }
        guard let entry=entries[destination] else { return .pending }
        switch entry {
        case .still(let url,_): return (try? Data(contentsOf:url,options:.mappedIfSafe)).map { .data($0) } ?? .unreadable
        // A poster with no movie behind it would look playable.
        case .stream(let asset,let stamp): return reachable ? .stream(asset,version:stamp) : .unavailable(reason:Self.unreachable,awaited:true)
        case .none(let file,_): return file
        }
    }

    /// The path an embed names, from the note's folder: read as the Mac reads it, kept to that
    /// folder. Nil for one that leaves it, by `..`, `~` or an absolute path to somewhere else.
    nonisolated static func relative(_ destination:String,note:String) -> String? {
        var path=destination.trimmingCharacters(in:.whitespacesAndNewlines)
        if let url=URL(string:path),let scheme=url.scheme,scheme.count > 1,!scheme.contains(".") {
            guard url.isFileURL else { return nil }
            path=url.path
        } else {
            if let cut=path.firstIndex(where:{ $0 == "#" || $0 == "?" }) { path=String(path[..<cut]) }
            path=path.removingPercentEncoding ?? path
        }
        guard !path.isEmpty,!path.hasPrefix("~"),!path.contains("\0") else { return nil }
        if path.hasPrefix("/") {
            let folder=(note as NSString).deletingLastPathComponent
            guard path.hasPrefix(folder+"/") else { return nil }
            path=String(path.dropFirst(folder.count+1))
        }
        let parts=path.split(separator:"/").filter { $0 != "." }
        guard !parts.isEmpty,!parts.contains("..") else { return nil }
        return parts.joined(separator:"/")
    }

    private static let outside=EmbedFile.unavailable(reason:"Not shown on iPhone: outside this note's folder, or a kind of file it does not show.")
    private nonisolated static func isMovie(_ path:String) -> Bool { ["mov","mp4","m4v"].contains((path as NSString).pathExtension.lowercased()) }

    /// Finds a file, or finds it again. What is shown of it stays until the answer is in.
    private func load(_ destination:String,known:String?) {
        guard !closed,loading[destination] == nil else { return }
        // A copy came alone, whatever its paths say.
        if case .copy=source { return settle(destination,.none(.unavailable(reason:Self.unavailable),again:false)) }
        guard let path=Self.relative(destination,note:source.path) else { return settle(destination,.none(Self.outside,again:false)) }
        switch source {
        case .copy: break
        case .files:
            guard let folder else { return settle(destination,.none(.unavailable(reason:Self.unavailable,action:Self.chooseFolder),again:true)) }
            let place=folder.folder,directory=folder.directory,movie=Self.isMovie(path),name=(path as NSString).lastPathComponent,copy=fresh(name)
            loading[destination]=Task { [weak self] in
                let found=await Task.detached { FileStore.sibling(path,in:place,directory:directory,movie:movie,known:known,into:copy) }.value
                let entry:Entry?
                switch found {
                case .still(let url,let stamp): entry = .still(url,stamp:stamp)
                case .movie(let handle,let size,let stamp):
                    // Played from the open file, which no rename or link can turn into another.
                    entry = .stream(AssetLoader.asset(name:name,total:size) { from,through in
                        let count=max(0,min(through,size-1)-from+1)
                        var bytes=Data(count:count)
                        let got=bytes.withUnsafeMutableBytes { pread(handle.fileDescriptor,$0.baseAddress,count,off_t(from)) }
                        guard got > 0 else { throw BridgeFailure.message("The movie can't be read.") }
                        return .piece(bytes.prefix(got),total:size,etag:stamp)
                    } failed: { _ in },stamp:stamp)
                case .same: entry=nil
                case .missing: entry = .none(.missing,again:true)
                case .outside: entry = .none(Self.outside,again:false)
                case .tooLarge(let bytes): entry = .none(.tooLarge(bytes:bytes),again:true)
                case .unreadable: entry = .none(.unreadable,again:true)
                }
                self?.finish(destination,entry,known:known)
            }
        case .mac(_,let note):
            guard let mac else { return settle(destination,.none(.unavailable(reason:"Add this Mac again in Settings."),again:false)) }
            var known=known
            let place=Self.isMovie(path) ? nil : kept.place(mac:mac.id,note:note,path:path)
            // A shown copy that is no longer on the phone (the 200 MB limit) is asked for whole.
            if known != nil,case .still(let url,_)?=entries[destination],!FileManager.default.fileExists(atPath:url.path) { known=nil }
            // Kept from an earlier open: shown at once, then checked with the Mac.
            if known == nil,entries[destination] == nil,let place,let etag=kept.find(place) {
                settle(destination,.still(place,stamp:etag));known=etag
            }
            loading[destination]=Task { [weak self,known] in
                guard let self else { return }
                let entry=await self.fetch(destination,path,from:mac,note:note,known:known,keep:place)
                self.finish(destination,entry,known:known)
            }
        }
    }

    private func settle(_ destination:String,_ entry:Entry) { entries[destination]=entry }
    /// A new temporary file's place, for one picture or drawing.
    private func fresh(_ name:String) -> URL {
        count += 1
        try? FileManager.default.createDirectory(at:temporary,withIntermediateDirectories:true)
        return temporary.appending(path:"\(count)-"+name)
    }
    private func ask(_ mac:PairedMac,_ note:String,_ path:String,from:Int,through:Int?=nil,ifMatch:String?=nil,ifNoneMatch:String?=nil) async throws -> AssetAnswer {
        let answer=try await client.asset(mac,doc:note,path:path,from:from,through:through,ifMatch:ifMatch,ifNoneMatch:ifNoneMatch)
        reached()
        return answer
    }

    private func finish(_ destination:String,_ entry:Entry?,known:String?) {
        loading[destination]=nil
        guard !closed,let entry else { return }
        // The same version as shown, or still not there for the same reason: nothing to draw again.
        if let known,entry.stamp == known,entries[destination]?.stamp == known { return }
        if case .none(let now,_)=entry,case .none(let before,_)?=entries[destination],String(describing:now) == String(describing:before) { return }
        entries[destination]=entry
        changed([destination])
    }

    /// One file from the Mac. Nil when the Mac says the version the phone has is still the one.
    /// A picture or drawing that came whole is kept at `keep`; one the Mac no longer serves is
    /// no longer kept.
    private func fetch(_ destination:String,_ path:String,from mac:PairedMac,note:String,known:String?,keep:URL?) async -> Entry? {
        do {
            #if DEBUG || PLAIN_TESTING
            // The screenshot of a Mac that does not answer.
            if ProcessInfo.processInfo.environment["PLAIN_TEST_SCREEN"]?.hasPrefix("embeds-offline") == true { throw URLError(.cannotConnectToHost) }
            #endif
            if Self.isMovie(path) {
                // One byte tells how long the movie is and which version: the rest is asked for as it plays.
                switch try await ask(mac,note,path,from:0,through:0,ifNoneMatch:known) {
                case .same: return nil
                case .piece(_,let total,let etag):
                    let client=client
                    return .stream(AssetLoader.asset(name:(path as NSString).lastPathComponent,total:total) { from,through in
                        try await client.asset(mac,doc:note,path:path,from:from,through:through,ifMatch:etag)
                    } failed: { [weak self] unreachable in Task { @MainActor in if unreachable { self?.lost() } else { self?.replaced(destination) } } },stamp:etag)
                case let other: return Self.failure(other)
                }
            }
            // A picture or drawing comes whole, in pieces written to a file as they come. A file
            // that changes on the way starts again, once.
            for attempt in 0..<2 {
                let file=fresh((path as NSString).lastPathComponent)
                guard FileManager.default.createFile(atPath:file.path,contents:nil,attributes:[.protectionKey:FileProtectionType.complete]) else { return .none(.unreadable,again:true) }
                let handle=try FileHandle(forWritingTo:file)
                defer { try? handle.close() }
                var got=0,version:String?
                pieces: while true {
                    switch try await ask(mac,note,path,from:got,ifMatch:version,ifNoneMatch:version == nil && attempt == 0 ? known : nil) {
                    case .same:
                        try? FileManager.default.removeItem(at:file)
                        return nil
                    case .piece(let bytes,let total,let etag):
                        guard total <= 20_000_000 else { keep.map(kept.drop);return .none(.tooLarge(bytes:total),again:true) }
                        try handle.write(contentsOf:bytes)
                        got += bytes.count;version=etag
                        if got >= total {
                            guard let keep else { return .still(file,stamp:etag) }
                            try handle.close()
                            let kept=kept
                            guard await Task.detached(operation:{ kept.keep(file,etag:etag,at:keep) }).value else { return .still(file,stamp:etag) }
                            Task.detached(priority:.utility) { kept.trim(sparing:keep) }
                            return .still(keep,stamp:etag)
                        }
                        guard !bytes.isEmpty else { return .none(.unreadable,again:true) }
                    case .changed:
                        try? FileManager.default.removeItem(at:file)
                        break pieces
                    case let other:
                        try? FileManager.default.removeItem(at:file)
                        // The Mac answered, and not with the file: what was kept of it goes.
                        keep.map(kept.drop)
                        return Self.failure(other)
                    }
                }
            }
            return .none(.unreadable,again:true)
        } catch {
            if BridgeClient.unreachable(error) { lost() }
            // What is already shown stays while the Mac is away: it was only being checked.
            if known != nil { return nil }
            return .none(BridgeClient.unreachable(error) ? .unavailable(reason:Self.unreachable,awaited:true) : .unreadable,again:true)
        }
    }

    private static func failure(_ answer:AssetAnswer) -> Entry {
        switch answer {
        case .missing: return .none(.missing,again:true)
        case .refused: return .none(outside,again:false)
        case .tooLarge(let bytes): return .none(.tooLarge(bytes:bytes),again:true)
        case .note(let words): return .none(.unavailable(reason:words),again:true)
        case .notPaired: return .none(.unavailable(reason:"Add this Mac again in Settings."),again:true)
        case .old: return .none(.unavailable(reason:"Update Plain on this Mac to see this here."),again:true)
        case .piece,.same,.changed: return .none(.unreadable,again:true)
        }
    }

    /// A request never reached the Mac: a movie that plays from there says so, and no longer offers Play.
    func lost() {
        guard !closed,case .mac=source,reachable else { return }
        reachable=false
        let streams=entries.compactMap { destination,entry -> String? in if case .stream=entry { return destination };return nil }
        if !streams.isEmpty { changed(streams) }
        lostMac()
    }

    /// The Mac answered a request: the movies that play from it offer Play again.
    func reached() {
        guard !closed,!reachable else { return }
        reachable=true
        let streams=entries.compactMap { destination,entry -> String? in if case .stream=entry { return destination };return nil }
        if !streams.isEmpty { changed(streams) }
    }
    /// The player asked the Mac for more of a movie and was told it is no longer the file shown,
    /// replaced or gone: it is looked for again, for its new first frame or the block that says why not.
    private func replaced(_ destination:String) {
        guard !closed,case .stream?=entries[destination] else { return }
        load(destination,known:nil)
    }
    /// Back in front, or the Mac answers again: what was not found is asked for again, and what is
    /// shown is checked for a newer version. A Mac that was away stays "not reachable" until it answers.
    func recheck() {
        guard !closed,lookedForFolder else { return }
        if case .files=source,folder == nil { return findFolder() }
        for (destination,entry) in entries {
            if case .none(_,let again)=entry,!again { continue }
            load(destination,known:entry.stamp)
        }
    }

    /// He removed the Mac this note is from: nothing more is asked of it, and each embed says so.
    func macRemoved() {
        guard !closed,case .mac=source,mac != nil else { return }
        mac=nil
        loading.values.forEach { $0.cancel() };loading=[:]
        let shown=Array(entries.keys)
        for destination in shown { entries[destination] = .none(.unavailable(reason:"Add this Mac again in Settings."),again:false) }
        if !shown.isEmpty { changed(shown) }
    }

    /// The Mac this note is from was paired again, with its new code: what it refused is asked for again.
    func macPaired(_ mac:PairedMac) {
        guard !closed,case .mac(let id,_)=source,id == mac.id else { return }
        self.mac=mac
        loading.values.forEach { $0.cancel() };loading=[:]
        // A movie is played with the code it was found with: all are looked for again.
        let shown=Array(entries.keys);entries=[:]
        changed(shown)
    }

    /// The folder he chose is kept: the files beside the note are looked for in it.
    func folderChosen() { findFolder() }

    private func findFolder() {
        let source=source,store=store
        Task { [weak self] in
            let found=await store.folder(of:source)
            guard let self else { if let scope=found?.scope { scope.stopAccessingSecurityScopedResource() };return }
            guard !self.closed,self.folder == nil else { found?.scope?.stopAccessingSecurityScopedResource();return }
            self.folder=found
            let first = !self.lookedForFolder
            self.lookedForFolder=true
            let asked=Array(self.waiting.union(self.entries.keys));self.waiting=[]
            if found != nil || first {
                for destination in asked { self.entries[destination]=nil }
                if !asked.isEmpty { self.changed(asked) }
            }
        }
    }
    var hasFolder:Bool { folder != nil }

    /// What a run that was stopped left behind: nothing of a note's files outlives the app.
    nonisolated static func sweep() {
        let folder=FileManager.default.temporaryDirectory
        for name in (try? FileManager.default.contentsOfDirectory(atPath:folder.path)) ?? [] where name.hasPrefix("plain-embeds-") { try? FileManager.default.removeItem(at:folder.appending(path:name)) }
    }
    /// The note closes: its temporary files go, and Plain stops reading its folder.
    func close() {
        closed=true
        loading.values.forEach { $0.cancel() };loading=[:]
        entries=[:]
        folder?.scope?.stopAccessingSecurityScopedResource();folder=nil
        try? FileManager.default.removeItem(at:temporary)
    }
}

/// The pictures and drawings fetched from the Macs, kept from one open of a note to the next, in
/// the app's Caches folder: iOS may empty it, and it is not in his backups. One file for a Mac, a
/// note and an embed's path together, so it is never shown for another note or another Mac. A
/// file is kept only once it came whole, with the version it came as; it keeps the protection of
/// the temporary file it was written to. 200 MB in all: past that, the files used longest ago go.
struct KeptFiles: Sendable {
    static let standard=KeptFiles(root:FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0].appending(path:"plain-kept"))
    static let limit=200_000_000
    let root:URL
    private static let version="com.clementrog.plain.etag"
    private static func digest(_ text:String) -> String { SHA256.hash(data:Data(text.utf8)).map { String(format:"%02x",$0) }.joined() }

    /// Where the file an embed names is kept: one folder for each Mac, one name for a note and a path.
    func place(mac:String,note:String,path:String) -> URL {
        root.appending(path:Self.digest(mac)).appending(path:Self.digest(note+"\u{0}"+path))
    }
    /// The version of the kept file, if one is kept there, marked as just used.
    func find(_ place:URL) -> String? {
        let size=getxattr(place.path,Self.version,nil,0,0,0)
        guard size > 0,size < 1024 else { return nil }
        var bytes=[UInt8](repeating:0,count:size)
        guard getxattr(place.path,Self.version,&bytes,size,0,0) == size,let etag=String(bytes:bytes,encoding:.utf8) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate:Date()],ofItemAtPath:place.path)
        return etag
    }
    /// A file that came whole as `etag` takes the place of what was kept there, in one move.
    func keep(_ file:URL,etag:String,at place:URL) -> Bool {
        guard (try? FileManager.default.createDirectory(at:place.deletingLastPathComponent(),withIntermediateDirectories:true)) != nil else { return false }
        let bytes=Array(etag.utf8)
        guard setxattr(file.path,Self.version,bytes,bytes.count,0,0) == 0 else { return false }
        return rename(file.path,place.path) == 0
    }
    func drop(_ place:URL) { try? FileManager.default.removeItem(at:place) }
    /// Everything kept from one Mac goes.
    func drop(mac:String) { try? FileManager.default.removeItem(at:root.appending(path:Self.digest(mac))) }
    /// Everything kept from a Mac that is no longer paired goes.
    func prune(keeping macs:[String]) {
        let paired=Set(macs.map(Self.digest))
        for name in (try? FileManager.default.contentsOfDirectory(atPath:root.path)) ?? [] where !paired.contains(name) {
            try? FileManager.default.removeItem(at:root.appending(path:name))
        }
    }
    /// Past `limit` in all, the files used longest ago go first, never `sparing`, just kept.
    func trim(limit:Int=Self.limit,sparing:URL?=nil) {
        let keys:[URLResourceKey]=[.contentModificationDateKey,.totalFileAllocatedSizeKey,.isRegularFileKey]
        guard let walk=FileManager.default.enumerator(at:root,includingPropertiesForKeys:keys) else { return }
        var files:[(url:URL,used:Date,size:Int)]=[]
        for case let url as URL in walk {
            guard let values=try? url.resourceValues(forKeys:Set(keys)),values.isRegularFile == true else { continue }
            files.append((url,values.contentModificationDate ?? .distantPast,values.totalFileAllocatedSize ?? 0))
        }
        var total=files.reduce(0) { $0+$1.size }
        for file in files.sorted(by:{ $0.used < $1.used }) where total > limit {
            if let sparing,file.url.standardizedFileURL == sparing.standardizedFileURL { continue }
            try? FileManager.default.removeItem(at:file.url)
            total -= file.size
        }
    }
}

/// A movie given to the system's player piece by piece: the player asks for the bytes it wants, and
/// each is fetched in spans of at most a megabyte, from the bridge (of the one version of the file
/// the poster was made from) or from a file kept open. Nothing is kept: a movie on the Mac is never
/// whole on the phone.
final class AssetLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    typealias Fetch=@Sendable (_ from:Int,_ through:Int) async throws -> AssetAnswer
    /// The source said the movie is no longer the file that was asked for.
    private struct Replaced: Error {}
    private let total:Int
    private let type:String?
    private let fetch:Fetch
    private let failed:@Sendable (_ unreachable:Bool)->Void
    private let queue=DispatchQueue(label:"plain.embed.loader")
    private let lock=NSLock()
    private var tasks:[ObjectIdentifier:Task<Void,Never>]=[:]
    /// Small enough that a movie starts soon on a slow link, large enough for few requests.
    static let span=1024*1024
    private nonisolated(unsafe) static var tie:UInt8=0

    /// The movie, as the player takes it. `failed` is told when a piece never reached its source
    /// (true) or when the source said the movie was replaced or is gone (false).
    static func asset(name:String,total:Int,fetch:@escaping Fetch,failed:@escaping @Sendable (Bool)->Void) -> AVURLAsset {
        let loader=AssetLoader(name:name,total:total,fetch:fetch,failed:failed)
        // A scheme of Plain's own: the player asks the loader for every byte, and the web for none.
        var address=URLComponents();address.scheme="plain-asset";address.host="mac";address.path="/"+UUID().uuidString+"/"+name
        let asset=AVURLAsset(url:address.url ?? URL(string:"plain-asset://mac/movie")!,options:[AVURLAssetReferenceRestrictionsKey:AVAssetReferenceRestrictions.forbidAll.rawValue])
        asset.resourceLoader.setDelegate(loader,queue:loader.queue)
        // The asset holds its loader weakly. Tied to it here, the loader lasts as long as anything
        // plays the asset, also once the note shows a newer version of the movie.
        objc_setAssociatedObject(asset,&tie,loader,.OBJC_ASSOCIATION_RETAIN)
        return asset
    }
    private init(name:String,total:Int,fetch:@escaping Fetch,failed:@escaping @Sendable (Bool)->Void) {
        self.total=total;self.fetch=fetch;self.failed=failed
        type=UTType(filenameExtension:(name as NSString).pathExtension.lowercased())?.identifier
        super.init()
    }

    func resourceLoader(_ loader:AVAssetResourceLoader,shouldWaitForLoadingOfRequestedResource request:AVAssetResourceLoadingRequest) -> Bool {
        if let information=request.contentInformationRequest {
            information.contentType=type
            information.contentLength=Int64(total)
            information.isByteRangeAccessSupported=true
        }
        guard let data=request.dataRequest else { request.finishLoading();return true }
        let start=Int(data.requestedOffset)
        let end=data.requestsAllDataToEndOfResource ? total : min(total,start+data.requestedLength)
        nonisolated(unsafe) let request=request,wanted=data
        let fetch=fetch,failed=failed,id=ObjectIdentifier(request)
        let task=Task { [weak self] in
            var at=start
            do {
                while at < end {
                    try Task.checkCancellation()
                    guard case .piece(let bytes,_,_)=try await fetch(at,min(end,at+Self.span)-1),!bytes.isEmpty else { throw Replaced() }
                    try Task.checkCancellation()
                    wanted.respond(with:bytes)
                    at += bytes.count
                }
                request.finishLoading()
            } catch is CancellationError {
            } catch let error as URLError where error.code == .cancelled {
                // The player no longer wants these bytes, after a seek for one.
            } catch {
                request.finishLoading(with:error)
                if BridgeClient.unreachable(error) { failed(true) } else if error is Replaced { failed(false) }
            }
            self?.forget(id)
        }
        lock.lock();tasks[id]=task;lock.unlock()
        return true
    }

    func resourceLoader(_ loader:AVAssetResourceLoader,didCancel request:AVAssetResourceLoadingRequest) {
        let id=ObjectIdentifier(request)
        lock.lock();let task=tasks.removeValue(forKey:id);lock.unlock()
        task?.cancel()
    }

    private func forget(_ id:ObjectIdentifier) { lock.lock();tasks[id]=nil;lock.unlock() }
}
