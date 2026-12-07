// Compiled only by bin/fixture, never linked into the app or installed bridge.
import Foundation
import Network
import Darwin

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
let files=BridgeFiles(roots:[root]),door=PhoneDoor(login:"owner@example.test",host:"127.0.0.1:7494",token:"plain-fixture-token")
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
