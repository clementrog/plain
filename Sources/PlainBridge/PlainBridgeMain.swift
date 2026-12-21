import Foundation
import Network
import Darwin

@main
enum PlainBridgeMain {
    static func main() {
        do {
            let args=Array(CommandLine.arguments.dropFirst())
            switch args {
            case ["--time-scan"]:
                let files=BridgeFiles(),start=DispatchTime.now().uptimeNanoseconds
                let result=files.coldScan()
                print("files=\(result.count) ms=\((DispatchTime.now().uptimeNanoseconds-start)/1_000_000)")
            case ["--token"]: print(try PairingToken.loadOrCreate())
            case ["--new-token"]: print(try PairingToken.loadOrCreate(replace:true))
            case []: try serve(identity:PhoneDoor.Identity.read())
            case let flag where flag.count == 2 && flag[0] == "--loopback-test":
                // Explicit simulator harness only. The LaunchAgent never passes this flag.
                try serve(identity:.init(login:flag[1],host:"127.0.0.1:7493"))
            default: throw DoorError(status:400,message:"Usage: plain-bridge [--token | --new-token | --time-scan | --loopback-test LOGIN]")
            }
        } catch { FileHandle.standardError.write(Data(("plain-bridge: \(error.localizedDescription)\n").utf8));exit(1) }
    }
    private static func serve(identity:PhoneDoor.Identity) throws -> Never {
        _=try PairingToken.loadOrCreate()
        let door=PhoneDoor(login:identity.login,host:identity.host,token:{ try PairingToken.existing(at:PairingToken.live) }), files=BridgeFiles()
        files.startScanning()
        let parameters=NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:NWEndpoint.Port(rawValue:PhoneDoor.localPort)!)
        parameters.allowLocalEndpointReuse=true
        let listener=try NWListener(using:parameters),queue=DispatchQueue(label:"plain.bridge.http")
        listener.stateUpdateHandler = { state in
            if case .failed(let error)=state { FileHandle.standardError.write(Data("plain-bridge: \(error)\n".utf8));exit(1) }
        }
        listener.newConnectionHandler = { HTTPConnection($0,queue:queue,door:door,bridge:files).start() }
        listener.start(queue:queue)
        withExtendedLifetime(listener) { dispatchMain() }
    }
}
