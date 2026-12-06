#if targetEnvironment(simulator) && (DEBUG || PLAIN_TESTING)
import SwiftUI
import UIKit
import Darwin

/// Test-only process clock, shared verbatim with the uncommitted blank app.
@MainActor
enum ProcessTiming {
    private static var scheduled=false
    private(set) static var hasDrawn=false
    static let enabled=ProcessInfo.processInfo.environment["PLAIN_PROCESS_TIMING"] == "1"
    static func drawn(then action:@escaping()->Void) {
        guard enabled,!scheduled else { return };scheduled=true
        var info=kinfo_proc(),length=MemoryLayout<kinfo_proc>.stride
        var mib:[Int32]=[CTL_KERN,KERN_PROC,KERN_PROC_PID,getpid()]
        let result=mib.withUnsafeMutableBufferPointer { sysctl($0.baseAddress,UInt32($0.count),&info,&length,nil,0) }
        let start=info.kp_proc.p_un.__p_starttime
        let began=Double(start.tv_sec)+Double(start.tv_usec)/1_000_000
        NextFrame.after {
            let end=Date().timeIntervalSince1970
            hasDrawn=true
            write(["pid":getpid(),"sysctl_status":result,"process_start":began,"first_frame":end,"launch_ms":(end-began)*1000],name:"plain-launch")
            action()
        }
    }
    static func write(_ value:[String:Any],name:String) {
        let folder=FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0]
        do {
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            try JSONSerialization.data(withJSONObject:value,options:.sortedKeys).write(to:folder.appending(path:name+".json"),options:.atomic)
        } catch { fputs("Could not write process timing: \(error)\n",stderr) }
    }
}
struct ProcessFrameProbe:UIViewRepresentable {
    let ready:Bool
    var afterFrame:()->Void = {}
    func makeUIView(context:Context) -> ProbeView { ProbeView() }
    func updateUIView(_ view:ProbeView,context:Context) { view.ready=ready;view.afterFrame=afterFrame;view.setNeedsDisplay() }
    final class ProbeView:UIView {
        var ready=false
        var afterFrame:()->Void = {}
        override init(frame:CGRect) { super.init(frame:frame);isOpaque=false;backgroundColor = .clear;isUserInteractionEnabled=false }
        required init?(coder:NSCoder) { fatalError() }
        override func draw(_ rect:CGRect) { super.draw(rect);if ready { ProcessTiming.drawn(then:afterFrame) } }
    }
}
@MainActor
private final class NextFrame:NSObject {
    private var work:(()->Void)?
    private var link:CADisplayLink?
    static func after(_ work:@escaping()->Void) {
        let target=NextFrame();target.work=work
        target.link=CADisplayLink(target:target,selector:#selector(target.frame))
        target.link?.add(to:.main,forMode:.common)
    }
    @objc private func frame() { link?.invalidate();link=nil;let action=work;work=nil;action?() }
}
#endif
