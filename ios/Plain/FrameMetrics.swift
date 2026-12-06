import UIKit
import PlainKit
import os.signpost

@MainActor
enum FrameMetrics {
    static let log=OSLog(subsystem:"com.clementrog.plain.ios",category:"frames")
    static var opening=false
    private static var started:TimeInterval=0
    private static var readMS:Double=0
    private static var styleMS:Double=0
    private static var cacheMS:Double=0
    private static var cacheHit=false
    nonisolated private static let traceLock=NSLock()
    nonisolated(unsafe) private static var events:[[String:Any]]=[]
    nonisolated(unsafe) private static var tracing=false
    nonisolated static func event(_ name:String,at:Double=Date().timeIntervalSince1970) {
        #if targetEnvironment(simulator) && (DEBUG || PLAIN_TESTING)
        if ProcessInfo.processInfo.environment["PLAIN_PROCESS_TIMING"] == "1" {
            traceLock.withLock { if tracing { events.append(["phase":name,"at":at]) } }
        }
        #endif
    }
    static func cached(_ milliseconds:Double,hit:Bool) { if opening { cacheMS=milliseconds;cacheHit=hit;readMS += milliseconds } }
    static func addRead(_ milliseconds:Double) { if opening { readMS += milliseconds } }
    static func addStyle(_ milliseconds:Double) { if opening { styleMS += milliseconds } }
    static func beginOpen() { started=ProcessInfo.processInfo.systemUptime;readMS=0;styleMS=0;cacheMS=0;cacheHit=false;opening=true;traceLock.withLock { events=[];tracing=true };event("tap");os_signpost(.begin,log:log,name:"Open file") }
    static func styledFrame(_ view:UIView) {
        guard opening else { return };event("glyphs");opening=false
        let glyphTime=ProcessInfo.processInfo.systemUptime
        let io=readMS,style=styleMS,begin=started,cache=cacheMS,hit=cacheHit
        FrameSignal.afterFrame {
            let end=ProcessInfo.processInfo.systemUptime
            #if targetEnvironment(simulator) && (DEBUG || PLAIN_TESTING)
            if ProcessTiming.enabled {
                let frame=(end-glyphTime)*1000,total=(end-begin)*1000
                event("first_frame")
                let trace=traceLock.withLock { tracing=false;return events }
                ProcessTiming.write(["trace":trace,"pid":getpid(),"bytes":(view as? PlainPhoneEditor)?.source.utf8.count ?? 0,"open_ms":total,"read_cache_ms":io,"cache_lookup_ms":cache,"cache_hit":hit,"initial_read_ms":io-cache,"parse_style_ms":style,"layout_ui_ms":total-io-style-frame,"first_frame_ms":frame],name:"plain-open")
            }
            #endif
            os_signpost(.end,log:log,name:"Open file")
        }
    }
}
@MainActor
private final class FrameSignal:NSObject {
    private var work:(()->Void)?
    private var link:CADisplayLink?
    static func afterFrame(_ work:@escaping()->Void) {
        let signal=FrameSignal();signal.work=work
        signal.link=CADisplayLink(target:signal,selector:#selector(signal.frame))
        signal.link?.add(to:.main,forMode:.common)
    }
    @objc private func frame() { link?.invalidate();link=nil;let action=work;work=nil;action?() }
}
