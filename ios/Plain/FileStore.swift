import Foundation

struct RawText: Sendable {
    var text:String
    var bom:Bool
    init(_ bytes:Data) throws {
        bom=bytes.starts(with:[0xEF,0xBB,0xBF])
        guard let text=String(validating:bom ? bytes.dropFirst(3) : bytes[...],as:UTF8.self) else { throw BridgeFailure.message("This file is not UTF-8.") }
        self.text=text
    }
    var bytes:Data { (bom ? Data([0xEF,0xBB,0xBF]) : Data())+Data(text.utf8) }
}
enum FileSource: Codable, Equatable, Sendable {
    case mac(id:String,path:String)
    case files(bookmark:Data,path:String)
    case copy(path:String)
    var path:String { switch self { case .mac(_,let p),.files(_,let p),.copy(let p):return p } }
    var key:String {
        let identity:String
        switch self { case .mac(let id,let path):identity=id+":"+path
        case .files(_,let path):identity="files:"+path
        case .copy(let path):identity="copy:"+path }
        return BridgeClient.hash(Data(identity.utf8))
    }
}
struct Recent: Codable, Identifiable, Equatable, Sendable {
    var source:FileSource
    var name:String
    var place:String
    var modified:Double
    var id:String { source.key }
    func matches(_ search:String) -> Bool {
        search.split(whereSeparator:\.isWhitespace).allSatisfy { term in
            name.localizedCaseInsensitiveContains(String(term)) || place.localizedCaseInsensitiveContains(String(term))
                || source.path.localizedCaseInsensitiveContains(String(term))
        }
    }
}
struct CachedFile: Codable, Sendable { var bytes:Data;var hash:String;var modified:Double }
struct SavedConflict: Codable, Sendable { var location:Int;var length:Int;var yours:String;var theirs:String;var base:String?;var theirLines:Range<Int>? }
struct Recovery: Codable, Sendable {
    var recent:Recent
    var base:Data
    var draft:Data
    var hash:String
    var modified:Double
    var conflicts:[SavedConflict]
    var selection:Int
    var top:Int
}
enum LocalSave: Sendable { case saved,changed(Data) }

actor FileStore {
    let root:URL
    init(root:URL=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appending(path:"Plain")) {
        self.root=root
    }
    private func url(_ name:String) -> URL { root.appending(path:name+".json") }
    private func load<T:Decodable>(_ name:String,as type:T.Type) -> T? { guard let data=try? Data(contentsOf:url(name)) else { return nil };return try? JSONDecoder().decode(type,from:data) }
    private func save<T:Encodable>(_ value:T,_ name:String) throws { try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true);try JSONEncoder().encode(value).write(to:url(name),options:.atomic) }
    func recents() -> [Recent] { load("recents",as:[Recent].self) ?? [] }
    func recents(_ values:[Recent]) throws { try save(values,"recents") }
    func cached(_ source:FileSource) -> CachedFile? { load("cache-"+source.key,as:CachedFile.self) }
    func cache(_ file:CachedFile,source:FileSource) throws { try save(file,"cache-"+source.key) }
    func recovery() -> Recovery? { load("recovery",as:Recovery.self) }
    func recovery(_ value:Recovery?) throws { if let value { try save(value,"recovery") } else { try? FileManager.default.removeItem(at:url("recovery")) } }
    func seen(_ bytes:Data,source:FileSource) throws { try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true);try bytes.write(to:root.appending(path:"seen-"+source.key),options:.atomic) }
    func seen(_ source:FileSource) -> Data? { try? Data(contentsOf:root.appending(path:"seen-"+source.key)) }

    func imported(_ url:URL,inPlace:Bool) throws -> (FileSource,Data) {
        let accessed=url.startAccessingSecurityScopedResource();defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let bytes=try coordinatedRead(url)
        _=try RawText(bytes)
        if inPlace {
            let bookmark=try url.bookmarkData(options:.minimalBookmark,includingResourceValuesForKeys:nil,relativeTo:nil)
            return (.files(bookmark:bookmark,path:url.path),bytes)
        }
        let folder=FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appending(path:UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let copy=folder.appending(path:url.lastPathComponent)
        try bytes.write(to:copy,options:.atomic)
        return (.copy(path:copy.path),bytes)
    }
    private func resolved(_ source:FileSource) throws -> URL {
        if case .files(let bookmark,_)=source {
            var stale=false
            let url=try URL(resolvingBookmarkData:bookmark,options:.withoutUI,relativeTo:nil,bookmarkDataIsStale:&stale)
            return url
        }
        return URL(fileURLWithPath:source.path)
    }
    private func coordinatedRead(_ url:URL) throws -> Data {
        var error:NSError?,result:Result<Data,Error>?
        NSFileCoordinator().coordinate(readingItemAt:url,options:.withoutChanges,error:&error) { url in
            result=Result { let handle=try FileHandle(forReadingFrom:url);defer { try? handle.close() };let bytes=try handle.read(upToCount:5_000_001) ?? Data();guard bytes.count <= 5_000_000 else { throw BridgeFailure.message("File exceeds 5 MB.") };_=try RawText(bytes);return bytes }
        }
        if let error { throw error };return try (result ?? .failure(BridgeFailure.message("Files could not coordinate access."))).get()
    }
    // MARK: The folder of a note from Files

    /// A folder he let Plain read, so that the pictures beside a note opened from Files show.
    struct Folder: Codable, Sendable { var path:String;var bookmark:Data }
    func folders() -> [Folder] { load("folders",as:[Folder].self) ?? [] }
    /// Keeps the right to read the folder he chose, for this launch and the next ones, when it holds
    /// the note: the note's own folder or one above it. False, and nothing kept, when it does not.
    func grant(_ url:URL,holding source:FileSource) throws -> Bool {
        let accessed=url.startAccessingSecurityScopedResource();defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let path=url.resolvingSymlinksInPath().path
        guard let note=try? resolved(source) else { return false }
        let own=note.deletingLastPathComponent().resolvingSymlinksInPath().path
        guard own == path || own.hasPrefix(path+"/") else { return false }
        let bookmark=try url.bookmarkData(options:.minimalBookmark,includingResourceValuesForKeys:nil,relativeTo:nil)
        try save(folders().filter { $0.path != path }+[Folder(path:path,bookmark:bookmark)],"folders")
        return true
    }
    /// The folder of a note, reached through a folder he chose: the note's own, or one above it.
    /// `directory` is that folder itself, opened now: what is beside the note is opened from it, so a
    /// folder moved or replaced by a link later leads nowhere else. `scope` is the folder he chose,
    /// with access to it started: the caller stops it when the note closes. A note in the app's own
    /// storage needs none. Nil when no folder he chose holds the note.
    func folder(of source:FileSource) -> NoteFolder? {
        guard let note=try? resolved(source) else { return nil }
        let own=note.deletingLastPathComponent().resolvingSymlinksInPath()
        // The deepest first: the least that holds the note.
        for known in folders().sorted(by:{ $0.path.count > $1.path.count }) where own.path == known.path || own.path.hasPrefix(known.path+"/") {
            var stale=false
            guard let scope=try? URL(resolvingBookmarkData:known.bookmark,options:.withoutUI,relativeTo:nil,bookmarkDataIsStale:&stale) else { continue }
            let accessed=scope.startAccessingSecurityScopedResource()
            let real=scope.resolvingSymlinksInPath().path
            if own.path == real || own.path.hasPrefix(real+"/"),let directory=Self.directory(own) { return NoteFolder(folder:own,directory:directory,scope:accessed ? scope : nil) }
            if accessed { scope.stopAccessingSecurityScopedResource() }
        }
        // A folder Plain may read anyway: its own, in tests and for a copy.
        let sandbox=URL(fileURLWithPath:NSHomeDirectory()).resolvingSymlinksInPath().path
        guard own.path.hasPrefix(sandbox+"/"),let directory=Self.directory(own) else { return nil }
        return NoteFolder(folder:own,directory:directory,scope:nil)
    }
    struct NoteFolder: Sendable { var folder:URL;var directory:FileHandle;var scope:URL? }
    /// A folder, open, to open what is in it from.
    nonisolated static func directory(_ url:URL) -> FileHandle? {
        let descriptor=open(url.path,O_RDONLY|O_DIRECTORY|O_CLOEXEC)
        return descriptor >= 0 ? FileHandle(fileDescriptor:descriptor,closeOnDealloc:true) : nil
    }
    /// What is at a path beside a note, written from the note's folder. It is opened from that folder
    /// as it was when the note opened (`directory`), with no link followed anywhere on the way and no
    /// `..`: never out of the folder. Opened inside the coordinated read and never reached by a path
    /// again: a picture or drawing is copied to `copy`, a movie stays open to be played from.
    /// `known` is the stamp of the version the caller has. Waits for a file that iCloud has not brought yet.
    nonisolated static func sibling(_ relative:String,in folder:URL,directory:FileHandle,movie:Bool,known:String?,into copy:URL) -> Sibling {
        let parts=relative.split(separator:"/",omittingEmptySubsequences:false)
        guard !relative.hasPrefix("/"),!parts.isEmpty,!parts.contains(where:{ $0.isEmpty || $0 == ".." || $0 == "." }) else { return .outside }
        var error:NSError?,result=Sibling.unreadable
        NSFileCoordinator().coordinate(readingItemAt:folder.appending(path:relative),options:[],error:&error) { _ in
            let descriptor=openat(directory.fileDescriptor,relative,O_RDONLY|O_NOFOLLOW_ANY|O_NONBLOCK|O_CLOEXEC)
            guard descriptor >= 0 else { result = errno == ENOENT || errno == ENOTDIR ? .missing : errno == ELOOP ? .outside : .unreadable;return }
            let handle=FileHandle(fileDescriptor:descriptor,closeOnDealloc:true)
            var status=stat()
            guard fstat(descriptor,&status) == 0,(status.st_mode & S_IFMT) == S_IFREG else { return }
            let size=Int(status.st_size),stamp="\(size)-\(status.st_mtimespec.tv_sec).\(status.st_mtimespec.tv_nsec)-\(status.st_ino)"
            if stamp == known { result = .same;return }
            if movie { result = .movie(handle,size:size,stamp:stamp);return }
            guard size <= 20_000_000 else { result = .tooLarge(size);return }
            guard let bytes=try? handle.read(upToCount:20_000_001),bytes.count <= 20_000_000,
                  (try? bytes.write(to:copy,options:.completeFileProtection)) != nil else { return }
            result = .still(copy,stamp:stamp)
        }
        return error == nil ? result : .unreadable
    }
    /// `still`: the copy made of a picture or drawing. `movie`: the movie itself, open. `same`: the version the caller has.
    enum Sibling: Sendable { case still(URL,stamp:String),movie(FileHandle,size:Int,stamp:String),same,missing,outside,tooLarge(Int),unreadable }

    func read(_ source:FileSource) throws -> Data {
        let url=try resolved(source),access=url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        return try coordinatedRead(url)
    }
    func place(_ source:FileSource) throws -> String {
        let url=try resolved(source),access=url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let values=try? url.resourceValues(forKeys:[.isUbiquitousItemKey,.ubiquitousItemContainerDisplayNameKey])
        let provider=values?.isUbiquitousItem == true ? (values?.ubiquitousItemContainerDisplayName ?? "iCloud Drive") : "Files"
        return provider+" › "+url.deletingLastPathComponent().lastPathComponent
    }
    func modificationDate(_ source:FileSource) throws -> Double {
        let url=try resolved(source),access=url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        return (try FileManager.default.attributesOfItem(atPath:url.path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
    }
    func write(_ bytes:Data,source:FileSource,base:Data) throws -> LocalSave {
        let url=try resolved(source),access=url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        var error:NSError?,result:Result<LocalSave,Error>?
        NSFileCoordinator().coordinate(writingItemAt:url,options:.forReplacing,error:&error) { target in
            result=Result {
                let handle=try FileHandle(forReadingFrom:target);defer { try? handle.close() }
                let current=try handle.read(upToCount:5_000_001) ?? Data()
                guard current.count <= 5_000_000 else { throw BridgeFailure.message("File exceeds 5 MB.") }
                _=try RawText(current)
                guard current == base else { return .changed(current) }
                try bytes.write(to:target,options:.atomic);return .saved
            }
        }
        if let error { throw error };return try (result ?? .failure(BridgeFailure.message("Files could not coordinate access."))).get()
    }
}
