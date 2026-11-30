import AppKit
import PlainKit

/// The speed numbers Plain must keep, measured by the app on itself in a real window.
/// It works on copies of the input files in a temp folder and never saves.
@MainActor
final class Bench {
    private let inputs: [URL]
    /// The temp folder this run made. nil until it exists: only that folder is ever removed.
    private var made: URL?

    init(files: [String]) {
        inputs = files.map { URL(fileURLWithPath: $0) }
    }

    func start() {
        Task { @MainActor in
            let status = await self.run()
            if let made = self.made { try? FileManager.default.removeItem(at: made) }
            exit(status)
        }
    }

    private func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    /// CPU time of the calling thread: the work it did, not the time it waited.
    private func threadTime() -> UInt64 { clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) }
    private func ms(_ from: UInt64, _ to: UInt64) -> Double { (Double(to) - Double(from)) / 1_000_000 }
    private func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

    private func summary(_ times: [Double]) -> String {
        let sorted = times.sorted()
        return String(format: "%.1f ms median, %.1f ms worst of %d", sorted[sorted.count / 2], sorted.last ?? 0, sorted.count)
    }

    private func median(_ times: [Double]) -> Double { times.sorted()[times.count / 2] }

    /// Reads the file, styles it, makes its tab, lays out and draws the first screen.
    /// Returns the time for all of it, and the part spent before the window exists.
    private func open(_ url: URL) -> (total: Double, load: Double, document: Document)? {
        let start = now()
        guard let document = try? Document(contentsOf: url, ofType: DocumentController.markdownType) else { return nil }
        let loaded = now()
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
        guard let window = document.editorController?.window else { return nil }
        window.displayIfNeeded()
        CATransaction.flush()
        return (ms(start, now()), ms(start, loaded), document)
    }

    private func close(_ document: Document) {
        document.updateChangeCount(.changeCleared)
        document.close()
    }

    private func run() async -> Int32 {
        guard inputs.count == 2 else {
            print("usage: Plain --bench <largest file> <30 KB file>")
            return 2
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("plain-bench-\(UUID().uuidString.prefix(8))")
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)) != nil else {
            print("BENCH: cannot make a temp folder")
            return 2
        }
        made = folder
        var copies: [URL] = []
        for (index, input) in inputs.enumerated() {
            let copy = folder.appendingPathComponent(index == 0 ? "large.md" : "medium.md")
            guard let data = try? Data(contentsOf: input), (try? data.write(to: copy)) != nil else {
                print("BENCH: cannot read \(input.path)")
                return 2
            }
            copies.append(copy)
            print("BENCH input \(index == 0 ? "large " : "medium"): \(input.lastPathComponent), \(data.count) bytes")
        }
        let large = copies[0], medium = copies[1]
        let began = now()
        // Plain is in front when a file is opened or typed in, and macOS runs the app in front on
        // its fast cores. Measured in the background, every number comes out two to three times worse.
        NSApp.activate(ignoringOtherApps: true)
        await pause(0.5)
        if !NSApp.isActive {
            let opener = Process()
            opener.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            opener.arguments = ["-a", Bundle.main.bundlePath]
            try? opener.run()
            await pause(1.5)
        }
        var inFront = NSApp.isActive
        var misses = 0
        func verdict(_ value: Double, _ target: Double) -> String {
            if value > target { misses += 1 }
            return String(format: "target %.0f ms: %@", target, value <= target ? "met" : "MISSED")
        }

        // One tab stays open the whole time, as when a link is clicked with Plain already running:
        // every file measured opens as a new tab next to it. A cold start is out of scope.
        let hostFile = folder.appendingPathComponent("already-open.md")
        try? Data("# Already open\n".utf8).write(to: hostFile)
        guard let host = open(hostFile) else { return 2 }
        let size = host.document.editorController?.window?.contentView?.frame.size ?? .zero
        print("BENCH window \(Int(size.width))x\(Int(size.height)) pt, release build, one other tab open")
        await pause(0.3)
        // Warm up: the first tab with real text pays for fonts once.
        if let warm = open(medium) {
            await pause(0.3)
            close(warm.document)
        }
        await pause(0.2)

        let opensBegan = now()
        // Opening: from reading the file to a styled first screen drawn. 15 opens, not 5: of 5, one
        // stalled open moves the median to the next one up; of 15, seven can stall before it leaves
        // the usual ones. The time moves with the load on the Mac all the same: opening is work on
        // the main thread, and a busy Mac slows that work. In eight runs of one build on the test Mac,
        // the largest file took 271 to 805 ms, with 269 to 748 ms on the main thread.
        // So compare two builds over several runs made in turn, not on one run each.
        for (name, url, target) in [("30 KB file", medium, 30.0), ("largest file", large, 200.0)] {
            var totals: [Double] = [], loads: [Double] = []
            for _ in 0..<15 {
                guard let opened = open(url) else { continue }
                totals.append(opened.total)
                loads.append(opened.load)
                await pause(0.15)
                close(opened.document)
                await pause(0.1)
            }
            guard !totals.isEmpty else { continue }
            print("BENCH open \(name): \(summary(totals)), \(verdict(median(totals), target)). "
                  + "Time from reading the file to its first screen drawn and committed "
                  + String(format: "(of which read, parse and style: %.1f ms).", median(loads)))
        }

        let opensTook = ms(opensBegan, now()) / 1000
        // Typing in the largest file: work done before the typed character is drawn.
        if let opened = open(large) {
            let document = opened.document
            await pause(0.3)
            if let view = document.editorController?.textView, let window = view.window {
                let text = document.content.string as NSString
                let line = text.paragraphRange(for: NSRange(location: min(400, text.length), length: 0))
                view.arm(caret: max(line.location, NSMaxRange(line) - 1))
                window.displayIfNeeded()
                // The target is work: the main thread's own time. The wall clock also counts waits on
                // the window server, which in a test Mac come and go by tens of ms whatever Plain does.
                var keys: [Double] = [], walls: [Double] = []
                var lastKey = now()
                for _ in 0..<20 {
                    let start = now(), work = threadTime()
                    lastKey = start
                    view.insertText("x", replacementRange: view.selectedRange())
                    window.displayIfNeeded()
                    CATransaction.flush()
                    keys.append(ms(work, threadTime()))
                    walls.append(ms(start, now()))
                    await pause(0.03)
                }
                var waited = 0.0
                while !document.content.isStyled && waited < 5 {
                    await pause(0.005)
                    waited += 0.005
                }
                print("BENCH typing in the largest file: \(summary(keys)), \(verdict(median(keys), 8)). "
                      + "Work on the main thread from the key to the character drawn and committed. "
                      + "Wall clock, waits on the window server included: \(summary(walls)). "
                      + String(format: "Styling, done off the main thread, caught up %.0f ms after the last key.",
                               max(0, ms(lastKey, document.content.lastStyledTime))))
            }
            close(document)
        }
        await pause(0.2)

        // Typing in a 30 KB file: styling up to date.
        if let opened = open(medium) {
            let document = opened.document
            await pause(0.3)
            if let view = document.editorController?.textView, let window = view.window {
                let text = document.content.string as NSString
                let line = text.paragraphRange(for: NSRange(location: min(400, text.length), length: 0))
                view.arm(caret: max(line.location, NSMaxRange(line) - 1))
                window.displayIfNeeded()
                var styled: [Double] = [], drawn: [Double] = []
                for _ in 0..<20 {
                    let start = now()
                    view.insertText("x", replacementRange: view.selectedRange())
                    var waited = 0.0
                    while !document.content.isStyled && waited < 2 {
                        await Task.yield()
                        if !document.content.isStyled {
                            await pause(0.001)
                            waited += 0.001
                        }
                    }
                    styled.append(ms(start, document.content.lastStyledTime))
                    window.displayIfNeeded()
                    CATransaction.flush()
                    drawn.append(ms(start, now()))
                    await pause(0.03)
                }
                print("BENCH typing in the 30 KB file: \(summary(styled)), \(verdict(median(styled), 16)). "
                      + "Time from the key to the whole file styled again. "
                      + String(format: "Drawn and committed after %.1f ms median.", median(drawn)))
            }
            close(document)
        }
        close(host.document)
        inFront = inFront && NSApp.isActive
        print("BENCH: \(4 - misses) of 4 targets met. Targets are not gates. "
              + (inFront ? "Plain was in front for the whole run."
                         : "Plain was NOT in front for the whole run: these numbers are worse than in real use.")
              + String(format: " The run took %.0f s, the opens %.0f s of it.", ms(began, now()) / 1000, opensTook))
        return 0
    }
}
