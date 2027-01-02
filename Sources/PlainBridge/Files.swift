import Foundation
import CryptoKit
import Darwin
import zlib

struct BridgeResponse {
    var status: Int = 200
    var bytes: Data
    var headers: [String:String] = [:]
    static func json<T: Encodable>(_ value: T) throws -> Self {
        let encoder=JSONEncoder();encoder.outputFormatting=[.withoutEscapingSlashes]
        return Self(bytes:try encoder.encode(value),headers:["Content-Type":"application/json"])
    }
    mutating func gzip() {
        var stream=z_stream()
        guard deflateInit2_(&stream,Z_DEFAULT_COMPRESSION,Z_DEFLATED,15+16,8,Z_DEFAULT_STRATEGY,ZLIB_VERSION,Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return }
        defer { deflateEnd(&stream) }
        var compressed=Data(count:Int(deflateBound(&stream,uLong(bytes.count))))
        let status=bytes.withUnsafeBytes { input in
            compressed.withUnsafeMutableBytes { output in
                stream.next_in=UnsafeMutablePointer(mutating:input.bindMemory(to:Bytef.self).baseAddress)
                stream.avail_in=uInt(input.count)
                stream.next_out=output.bindMemory(to:Bytef.self).baseAddress
                stream.avail_out=uInt(output.count)
                return deflate(&stream,Z_FINISH)
            }
        }
        guard status == Z_STREAM_END else { return }
        compressed.count=Int(stream.total_out)
        bytes=compressed;headers["Content-Encoding"]="gzip"
    }
}
struct FileVersion: Codable { let hash: String; let modified: Double }
struct RecentFile: Codable { let path: String; let name: String; let place: String; let modified: Double; let bytes: Int }

/// The folders the phone may open. Settings > iPhone on the Mac writes them, `PhoneBridge.swift` there; the bridge only reads.
struct SharedFolders: Codable {
    /// In the Mac's order, the home folder written `~`.
    let folders: [String]
    static let live = PairingToken.live.deletingLastPathComponent().appending(path:"folders.json")
    /// Nothing at all when the list is gone or cannot be read.
    static func read(at url:URL=live) -> [String] {
        (try? JSONDecoder().decode(Self.self,from:Data(contentsOf:url)))?.folders ?? []
    }
    static func path(of folder:String) -> String? {
        if folder.hasPrefix("/") { return folder }
        guard folder == "~" || folder.hasPrefix("~/") else { return nil }
        return FileManager.default.homeDirectoryForCurrentUser.path+folder.dropFirst()
    }
}

/// File operations and write comparisons stay serial. Scans cannot hold up an open.
final class BridgeFiles: @unchecked Sendable {
    let queue=DispatchQueue(label:"plain.bridge.files")
    /// Send to Agent: its own queue, which reads through `queue`.
    var send=BridgeSend()
    let scanQueue=DispatchQueue(label:"plain.bridge.scan")
    /// The files beside a note, for the phone's previews: read one at a time, apart from opens and saves.
    let assetQueue=DispatchQueue(label:"plain.bridge.assets")
    private let assetSlot=DispatchSemaphore(value:1)
    private let scanLock=NSCondition()
    private var scanGeneration=0
    private var scanning=false
    private var scanTimer:DispatchSourceTimer?
    /// Asked for each request: a folder added or removed on the Mac counts from the next one on.
    private let listed: @Sendable () -> [String]
    /// Where the listed folders really are. One that is gone opens nothing.
    var roots: [URL] { listed().compactMap { SharedFolders.path(of:$0).flatMap(Self.real).map { URL(fileURLWithPath:$0) } } }
    private var scan: (date:Date,roots:[URL],files:[RecentFile])?
    static let extensions:Set<String>=["md","markdown","yml","yaml"]
    static let pruned:Set<String>=["node_modules",".git",".next","dist","build",".venv","vendor","Pods","DerivedData",".build","target",".worktrees"]
    init(listed: @escaping @Sendable () -> [String] = { SharedFolders.read() }) { self.listed=listed }
    convenience init(roots: [URL]) { let paths=roots.map(\.path);self.init(listed:{ paths }) }
    static func real(_ path:String) -> String? {
        guard let p=realpath(path,nil) else { return nil };defer { free(p) };return String(cString:p)
    }
    static func hash(_ bytes:Data) -> String { SHA256.hash(data:bytes).map { String(format:"%02x",$0) }.joined() }
    func resolve(_ path:String) throws -> URL { try resolve(path,in:roots) }
    private func resolve(_ path:String,in roots:[URL]) throws -> URL {
        guard path.hasPrefix("/"), !path.contains("\0"), !path.split(separator:"/").contains(".."),
              Self.extensions.contains(URL(fileURLWithPath:path).pathExtension.lowercased()),
              let real=Self.real(path),Self.extensions.contains(URL(fileURLWithPath:real).pathExtension.lowercased()),
              roots.contains(where:{ real.hasPrefix($0.path+"/") }) else { throw DoorError(status:403,message:"File is outside the allowed folders.") }
        var st=stat()
        guard stat(real,&st) == 0, st.st_mode & S_IFMT == S_IFREG else { throw DoorError(status:404,message:"Not a regular file.") }
        return URL(fileURLWithPath:real)
    }
    func read(_ url:URL) throws -> Data {
        let handle=try FileHandle(forReadingFrom:url);defer { try? handle.close() }
        let bytes=try handle.read(upToCount:PhoneDoor.maxBody+1) ?? Data()
        guard bytes.count <= PhoneDoor.maxBody else { throw DoorError(status:413,message:"File exceeds 5 MB.") }
        guard FileCodec.decode(bytes) != nil else { throw DoorError(status:415,message:"File is not UTF-8.") }
        return bytes
    }
    func version(_ url:URL,_ bytes:Data) -> FileVersion {
        let attrs=try? FileManager.default.attributesOfItem(atPath:url.path)
        return FileVersion(hash:Self.hash(bytes),modified:(attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
    }
    func fileResponse(_ url:URL,status:Int=200) throws -> BridgeResponse {
        let bytes=try read(url),v=version(url,bytes)
        return BridgeResponse(status:status,bytes:bytes,headers:["Content-Type":"text/plain; charset=utf-8","ETag":"\"\(v.hash)\"","X-Plain-Modified":String(v.modified),"X-Plain-Path":url.path.addingPercentEncoding(withAllowedCharacters:.urlPathAllowed) ?? ""])
    }
    /// Warm before the listener accepts requests, then keep the list about a minute old.
    func startScanning() {
        scanLock.lock();defer { scanLock.unlock() }
        guard scanTimer == nil else { return }
        startScanLocked(now:Date())
        let timer=DispatchSource.makeTimerSource(queue:scanQueue)
        timer.schedule(deadline:.now()+60,repeating:60)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.scanLock.lock();defer { self.scanLock.unlock() }
            self.startScanLocked(now:Date())
        }
        scanTimer=timer;timer.resume()
    }
    deinit { scanTimer?.cancel() }
    // Called with scanLock held. A write during a scan discards it and queues one fresh scan.
    private func startScanLocked(now:Date) {
        guard !scanning else { return }
        scanning=true
        let generation=scanGeneration
        scanQueue.async {
            let roots=self.roots,result=self.coldScan(now:now,in:roots)
            self.scanLock.lock();defer { self.scanLock.unlock() }
            self.scanning=false
            if self.scanGeneration == generation { self.scan=(now,roots,result) }
            else { self.startScanLocked(now:Date()) }
            self.scanLock.broadcast()
        }
    }
    func recents(now:Date=Date()) -> [RecentFile] {
        let roots=self.roots
        scanLock.lock();defer { scanLock.unlock() }
        // Other folders than the last scan went through: its list is not theirs.
        if let scan,scan.roots != roots { self.scan=nil;scanGeneration += 1 }
        if scan == nil || now.timeIntervalSince(scan!.date) >= 60 { startScanLocked(now:now) }
        // Only a cold bridge waits. A rescan never removes the last finished result.
        while scan == nil { scanLock.wait() }
        return scan!.files.filter { file in roots.contains { file.path.hasPrefix($0.path+"/") } }
    }
    func coldScan(now:Date=Date()) -> [RecentFile] { coldScan(now:now,in:roots) }
    private func coldScan(now:Date,in roots:[URL]) -> [RecentFile] {
        var files:[String:RecentFile]=[:]
        let cutoff=now.addingTimeInterval(-14*86400).timeIntervalSince1970
        for root in roots {
            var folders=[root.path]
            while let folder=folders.popLast() {
                guard let directory=opendir(folder) else { continue }
                defer { closedir(directory) }
                while let entry=readdir(directory) {
                    let name=withUnsafePointer(to:&entry.pointee.d_name) { pointer in
                        pointer.withMemoryRebound(to:CChar.self,capacity:Int(entry.pointee.d_namlen)+1) { String(cString:$0) }
                    }
                    guard name != ".",name != "..",!Self.pruned.contains(name) else { continue }
                    let path=folder+"/"+name,type=Int32(entry.pointee.d_type)
                    var st=stat()
                    if type == DT_DIR { folders.append(path);continue }
                    if type == DT_UNKNOWN {
                        guard lstat(path,&st) == 0 else { continue }
                        if st.st_mode & S_IFMT == S_IFDIR { folders.append(path);continue }
                    }
                    guard let dot=name.lastIndex(of:"."),Self.extensions.contains(name[name.index(after:dot)...].lowercased()) else { continue }
                    // Read metadata only for allowed names. lstat keeps symlinks physical,
                    // matching URLResourceValues, then resolve validates their canonical target.
                    if type != DT_UNKNOWN { guard lstat(path,&st) == 0 else { continue } }
                    let date=Double(st.st_mtimespec.tv_sec)+Double(st.st_mtimespec.tv_nsec)/1_000_000_000
                    guard date >= cutoff,st.st_size <= PhoneDoor.maxBody,
                          let canonical=try? resolve(path,in:roots) else { continue }
                    let relative=String(canonical.deletingLastPathComponent().path.dropFirst(root.deletingLastPathComponent().path.count+1))
                    files[canonical.path]=RecentFile(path:canonical.path,name:canonical.lastPathComponent,place:relative,modified:date,bytes:Int(st.st_size))
                }
            }
        }
        return Array(files.values.sorted { $0.modified > $1.modified }.prefix(5000))
    }
    func handle(_ head:RequestHead,body:Data) throws -> BridgeResponse {
        guard let components=URLComponents(string:head.path) else { throw RequestHead.malformed }
        if components.path == "/v1/recents" {
            var response=try BridgeResponse.json(recents())
            // URLSession advertises gzip and decodes it transparently, including on older phones.
            if head.headers["accept-encoding"]?.split(separator:",").contains(where:{ $0.trimmingCharacters(in:.whitespaces) == "gzip" }) == true { response.gzip() }
            response.headers["Vary"]="Accept-Encoding"
            return response
        }
        if components.path == "/v1/folders" { return try .json(SharedFolders(folders:listed())) }
        if components.path == "/v1/asset" { return try asset(head,components) }
        if components.path == "/v1/send" { dispatchPrecondition(condition:.onQueue(send.queue));return try send.handle(head,files:self) }
        let paths=components.queryItems?.filter { $0.name == "path" } ?? []
        guard paths.count == 1,let path=paths[0].value else { throw RequestHead.malformed }
        let url=try resolve(path)
        if components.path == "/v1/version" { let data=try read(url);return try .json(version(url,data)) }
        if head.method == "GET" { return try fileResponse(url) }
        guard body.count <= PhoneDoor.maxBody else { throw DoorError(status:413,message:"File exceeds 5 MB.") }
        guard FileCodec.decode(body) != nil else { throw DoorError(status:415,message:"File is not UTF-8.") }
        guard let expected=head.headers["if-match"] else { throw DoorError(status:428,message:"If-Match required.") }
        let current=try read(url)
        guard expected == "\"\(Self.hash(current))\"" || expected == Self.hash(current) else { return try fileResponse(try resolve(path),status:409) }
        do { try FileCodec.writeAtomically(body,to:url,replacing:.version(current)) }
        catch PlainError.changedOnDisk { return try fileResponse(try resolve(path),status:409) }
        scanLock.lock();scanGeneration += 1;startScanLocked(now:Date());scanLock.unlock()
        return try .json(version(url,body))
    }
}

/// A picture, drawing or movie beside a note, for the phone's previews. Read only, behind the same
/// door as every route. Only what the phone draws or plays, only inside the folder of a note the
/// phone may open, through no symlink, never a folder's listing, and never more than `maxPiece`
/// bytes in one answer: a movie is asked for range by range and is never whole in memory.
extension BridgeFiles {
    static let movieExtensions:Set<String>=["mov","mp4","m4v"]
    static let assetExtensions:Set<String>=movieExtensions.union(["png","jpg","jpeg","gif","webp","heic","heif","tif","tiff","bmp","pdf","excalidraw"])
    /// The most a picture or drawing can be: what the Mac makes a preview from.
    static let maxPreview=20_000_000
    static let maxPiece=4*1024*1024
    /// How long an answer may take to leave before its connection is dropped.
    static var assetSendLimit:TimeInterval=60

    /// Waits for the one slot, and gives what frees it: once, however many times it is called.
    func holdAssetSlot() -> ()->Void {
        assetSlot.wait()
        let lock=NSLock()
        var freed=false
        return { [assetSlot] in
            lock.lock();let first = !freed;freed=true;lock.unlock()
            if first { assetSlot.signal() }
        }
    }

    /// `mark` says what a refusal is about, in `X-Plain-Asset`: "note" for the note itself, "refused"
    /// for the path beside it, "missing" for a file that is not there. The door's own refusals carry
    /// none, nor does the 404 of a bridge that has no such route yet.
    private static func refusal(_ status:Int,_ message:String,mark:String?=nil,headers:[String:String]=[:]) -> BridgeResponse {
        var all=headers;all["Content-Type"]="text/plain; charset=utf-8"
        if let mark { all["X-Plain-Asset"]=mark }
        return BridgeResponse(status:status,bytes:Data(message.utf8),headers:all)
    }

    func asset(_ head:RequestHead,_ components:URLComponents) throws -> BridgeResponse {
        func one(_ name:String) throws -> String {
            let items=components.queryItems?.filter { $0.name == name } ?? []
            guard items.count == 1,let value=items[0].value else { throw RequestHead.malformed }
            return value
        }
        let doc=try one("doc"),path=try one("path")
        // The note is one the phone can open, by the code that opens it.
        let note:URL
        do { note=try resolve(doc);_=try read(note) }
        catch let error as DoorError { return Self.refusal(error.status,error.message,mark:"note") }
        let outside=Self.refusal(403,"Not a file the phone shows beside this note.",mark:"refused")
        // `./shot.png` is `shot.png`. No way up, no hidden name.
        let parts=path.split(separator:"/").filter { $0 != "." }
        guard !path.hasPrefix("/"),!path.hasPrefix("~"),!path.contains("\0"),path.utf8.count <= 1024,
              let name=parts.last,!parts.contains(where:{ $0.hasPrefix(".") }) else { return outside }
        let ext=URL(fileURLWithPath:String(name)).pathExtension.lowercased()
        guard Self.assetExtensions.contains(ext) else { return outside }
        // Opened once, through no symlink anywhere in its path: with no `..` either, what opens is
        // inside the note's real folder. Everything after is asked of this descriptor.
        let full=note.deletingLastPathComponent().path+"/"+parts.joined(separator:"/")
        let descriptor=open(full,O_RDONLY|O_NOFOLLOW_ANY|O_NONBLOCK|O_CLOEXEC)
        guard descriptor >= 0 else { return errno == ELOOP ? outside : Self.refusal(404,"Not found.",mark:"missing") }
        defer { close(descriptor) }
        var st=stat()
        guard fstat(descriptor,&st) == 0,st.st_mode & S_IFMT == S_IFREG else { return Self.refusal(404,"Not found.",mark:"missing") }
        let total=Int(st.st_size)
        guard Self.movieExtensions.contains(ext) || total <= Self.maxPreview else {
            return Self.refusal(413,"Too large for a preview.",headers:["X-Plain-Asset-Size":String(total)])
        }
        let etag="\"\(total)-\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)-\(st.st_ino)\""
        if head.headers["if-none-match"] == etag { return BridgeResponse(status:304,bytes:Data(),headers:["ETag":etag]) }
        if let expected=head.headers["if-match"],expected != etag { return Self.refusal(412,"The file changed.",headers:["ETag":etag]) }
        guard let range=head.headers["range"] else { return Self.refusal(400,"Range required.") }
        let unsatisfied=Self.refusal(416,"No such range.",headers:["Content-Range":"bytes */\(total)","ETag":etag])
        guard range.hasPrefix("bytes=") else { return unsatisfied }
        let ends=range.dropFirst(6).split(separator:"-",maxSplits:1,omittingEmptySubsequences:false)
        func digits(_ text:Substring) -> Int? { !text.isEmpty && text.utf8.allSatisfy({ (48...57).contains($0) }) ? Int(text) : nil }
        guard ends.count == 2,let start=digits(ends[0]),start < total,ends[1].isEmpty || digits(ends[1]) != nil else { return unsatisfied }
        let last=min(digits(ends[1]) ?? total-1,total-1,start+Self.maxPiece-1)
        guard last >= start else { return unsatisfied }
        var bytes=Data(count:last-start+1)
        var got=0
        while got < bytes.count {
            let count=bytes.withUnsafeMutableBytes { pread(descriptor,$0.baseAddress!+got,$0.count-got,off_t(start+got)) }
            if count < 0,errno == EINTR { continue }
            guard count > 0 else { break }
            got += count
        }
        // Cut short since its size was read: the phone starts again.
        guard got == bytes.count else { return Self.refusal(412,"The file changed.") }
        return BridgeResponse(status:206,bytes:bytes,headers:["Content-Type":"application/octet-stream","Content-Range":"bytes \(start)-\(last)/\(total)","ETag":etag,"Accept-Ranges":"bytes"])
    }
}
