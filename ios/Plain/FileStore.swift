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
}
struct CachedFile: Codable, Sendable { var bytes:Data;var hash:String;var modified:Double }
struct SavedConflict: Codable, Sendable { var location:Int;var length:Int;var yours:String;var theirs:String;var base:String? }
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
