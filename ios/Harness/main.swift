// Compiled only by bin/fixture, never linked into the app or installed bridge.
import Foundation
import Network
import Darwin
import AVFoundation

let root=URL(fileURLWithPath:CommandLine.arguments[1])
try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
let paragraph="Read the exact Markdown, then make one small edit. This synthetic paragraph is here to measure the editor.\n\n"
let sample="""
# Launch plan

Send a **quiet** first build to a few testers.<!-- note: Shorter: one sentence is enough --> Use [launch-notes.md](launch-notes.md) to track what we learn.

- Share the build on Friday
- Ask for notes
- Draft a launch post

## Next steps

- [ ] Write the release notes
- [x] Send the test invite
- [ ] Check the link

## Schedule

| Week | Goal | Owner |
| --- | --- | --- |
| 1 | Test the build | Mina |
| 2 | Open invites to the first group | Jules |
| 3 | Send the update | Ellis |

### Preview build

<!-- note: line 2: Check this command -->
```sh
npm run build
npm run preview
```

> Keep the first build small.
> Leave room for what we learn.

## Risks

The invite link can expire before Friday. Send it on Thursday evening and check it twice.

"""

var bytes=Data(sample.utf8)
while bytes.count < 30_000 { bytes += Data(paragraph.utf8) }
try bytes.write(to:root.appending(path:"plan.md"))
try Data("# Launch notes\n\nTrack what we learn.\n".utf8).write(to:root.appending(path:"launch-notes.md"))

// A note with one of each embed beside it: a drawing and a picture from the repo's samples, a movie
// made here, and a picture that is not there. Invented words.
let embeds="""
# Field notes

The flow we agreed on, drawn on Monday.

![The flow](flow.excalidraw "How a note reaches the phone")

The hills at dusk, from the ridge.

![Hills](hills@2x.png "Hills at dusk")

The walk-through, recorded on Tuesday.

![Walk-through](walk.mov "Walk-through, first cut")

A chart that is not there yet.

![Chart](chart.png)

## After the embeds


"""
try (Data(embeds.utf8)+Data(String(repeating:paragraph,count:12).utf8)).write(to:root.appending(path:"embeds.md"))
for name in ["flow.excalidraw","hills@2x.png"] {
    try FileManager.default.copyItem(at:URL(fileURLWithPath:"samples/"+name),to:root.appending(path:name))
}
/// A few seconds of noise, which no encoder makes small: more than one answer of the bridge holds,
/// so playing it asks for several, and for its end first, where a recording keeps its index.
func writeMovie(to url:URL,width:Int=640,height:Int=360,seconds:Int=6) -> Bool {
    guard let writer=try? AVAssetWriter(outputURL:url,fileType:.mov) else { return false }
    let input=AVAssetWriterInput(mediaType:.video,outputSettings:[AVVideoCodecKey:AVVideoCodecType.h264,AVVideoWidthKey:width,AVVideoHeightKey:height,
        AVVideoCompressionPropertiesKey:[AVVideoAverageBitRateKey:9_000_000]])
    input.expectsMediaDataInRealTime=false
    let pixels:[String:Any]=[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,kCVPixelBufferWidthKey as String:width,kCVPixelBufferHeightKey as String:height]
    let adaptor=AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,sourcePixelBufferAttributes:pixels)
    writer.add(input)
    guard writer.startWriting() else { return false }
    writer.startSession(atSourceTime:.zero)
    let perSecond:Int32=10
    for frame in 0..<seconds*Int(perSecond) {
        let waited=Date()
        while !input.isReadyForMoreMediaData,Date().timeIntervalSince(waited) < 5 { usleep(2000) }
        var made:CVPixelBuffer?
        CVPixelBufferCreate(nil,width,height,kCVPixelFormatType_32BGRA,pixels as CFDictionary,&made)
        guard let buffer=made else { return false }
        CVPixelBufferLockBaseAddress(buffer,[])
        if let base=CVPixelBufferGetBaseAddress(buffer) {
            // The first frame is the poster: one calm blue, so a screenshot of it is the same each time.
            if frame == 0 { memset_pattern4(base,[UInt8(150),UInt8(110),UInt8(70),UInt8(255)],CVPixelBufferGetDataSize(buffer)) }
            else { arc4random_buf(base,CVPixelBufferGetDataSize(buffer)) }
        }
        CVPixelBufferUnlockBaseAddress(buffer,[])
        guard adaptor.append(buffer,withPresentationTime:CMTime(value:CMTimeValue(frame),timescale:perSecond)) else { return false }
    }
    input.markAsFinished()
    writer.endSession(atSourceTime:CMTime(value:CMTimeValue(seconds),timescale:1))
    let done=DispatchSemaphore(value:0)
    writer.finishWriting { done.signal() }
    done.wait()
    return writer.status == .completed
}
guard writeMovie(to:root.appending(path:"walk.mov")) else { fputs("Fixture movie could not be written\n",stderr);exit(1) }
let files=BridgeFiles(roots:[root]),door=PhoneDoor(login:"owner@example.test",host:"127.0.0.1:7494",token:{ "plain-fixture-token" })
let parameters=NWParameters.tcp
parameters.requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:7494)
let listener=try NWListener(using:parameters),queue=DispatchQueue(label:"plain.fixture.http")
listener.stateUpdateHandler={ state in
    if case .ready=state { FileManager.default.createFile(atPath:root.appending(path:"ready").path,contents:Data()) }
    if case .failed(let error)=state { fputs("Fixture listener failed: \(error)\n",stderr);exit(1) }
}
listener.newConnectionHandler={ HTTPConnection($0,queue:queue,door:door,bridge:files).start() }
listener.start(queue:queue)
withExtendedLifetime(listener) { dispatchMain() }
