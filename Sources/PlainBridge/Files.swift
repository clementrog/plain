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

/// File operations and write comparisons stay serial. Scans cannot hold up an open.
final class BridgeFiles: @unchecked Sendable {
    let queue=DispatchQueue(label:"plain.bridge.files")
    /// Send to Agent: its own queue, which reads through `queue`.
    var send=BridgeSend()
    let scanQueue=DispatchQueue(label:"plain.bridge.scan")
    private let scanLock=NSCondition()
    private var scanGeneration=0
    private var scanning=false
    private var scanTimer:DispatchSourceTimer?
    let roots: [URL]
    private var scan: (date:Date,files:[RecentFile])?
    static let extensions:Set<String>=["md","markdown","yml","yaml"]
    static let pruned:Set<String>=["node_modules",".git",".next","dist","build",".venv","vendor","Pods","DerivedData",".build","target",".worktrees"]
    init(roots: [URL] = ["projects","clients",".claude/plans"].map { FileManager.default.homeDirectoryForCurrentUser.appending(path:$0) }) {
        self.roots=roots.compactMap { Self.real($0.path).map { URL(fileURLWithPath:$0) } }
    }
    static func real(_ path:String) -> String? {
        guard let p=realpath(path,nil) else { return nil };defer { free(p) };return String(cString:p)
    }
    static func hash(_ bytes:Data) -> String { SHA256.hash(data:bytes).map { String(format:"%02x",$0) }.joined() }
    func resolve(_ path:String) throws -> URL {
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
            let result=self.coldScan(now:now)
            self.scanLock.lock();defer { self.scanLock.unlock() }
            self.scanning=false
            if self.scanGeneration == generation { self.scan=(now,result) }
            else { self.startScanLocked(now:Date()) }
            self.scanLock.broadcast()
        }
    }
    func recents(now:Date=Date()) -> [RecentFile] {
        scanLock.lock();defer { scanLock.unlock() }
        if scan == nil || now.timeIntervalSince(scan!.date) >= 60 { startScanLocked(now:now) }
        // Only a cold bridge waits. A rescan never removes the last finished result.
        while scan == nil { scanLock.wait() }
        return scan!.files
    }
    func coldScan(now:Date=Date()) -> [RecentFile] {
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
                          let canonical=try? resolve(path) else { continue }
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
