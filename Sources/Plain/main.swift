import AppKit
import PlainKit

setvbuf(stdout, nil, _IOLBF, 0)

let arguments = Array(CommandLine.arguments.dropFirst())

// `Plain --wait file…` runs in the terminal and waits for the tabs it opened in the app. Before
// NSApplication: this process must never become a second Plain.
if arguments.first == "--wait" {
    exit(Wait.run(Array(arguments.dropFirst())))
}
// `Plain --open file…`: an agent opens docs for him; Plain comes forward once, on the last one.
if arguments.first == "--open" { exit(Wait.runOpen(Array(arguments.dropFirst()))) }

// `Plain --record-write`, the hook an agent runs after each write (see Handoff.swift): no app, fast.
if arguments.first == "--record-write" { exit(Writers.runHook(Array(arguments.dropFirst()))) }
// `Plain --record-stop`, the hook an agent runs at the end of each turn (see AgentTurns.swift).
if arguments.first == "--record-stop" { exit(Turns.runHook(Array(arguments.dropFirst()))) }
// `Plain --wait-turn`, which the other Mac's Plain runs over ssh after a send from there.
if arguments.first == "--wait-turn" { exit(Turns.runWait(Array(arguments.dropFirst()))) }

// `Plain --deliver` and `Plain --open-session`, which the other Mac's Plain runs over ssh for a copy of
// a file of this Mac (see HandoffRemote.swift): no app.
if arguments.first == "--deliver" { exit(Remote.runDeliver(Array(arguments.dropFirst()))) }
if arguments.first == "--owner" { exit(Remote.runOwner(Array(arguments.dropFirst()))) }
if arguments.first == "--open-session" { exit(Remote.runOpenSession(Array(arguments.dropFirst()))) }
// `Plain --send`, which the phone bridge runs for Send to Agent from the iPhone (see HandoffPhone.swift): no app.
if arguments.first == "--send" { exit(PhoneSend.run(Array(arguments.dropFirst()))) }
// What an agent runs after Settings > iPhone was turned off while Tailscale was off: no app. See PhoneBridge.swift.
if arguments.first == "--close-port" { PhoneBridge.finishOff(); exit(0) }

// Agents also run these from sandboxes or SSH sessions, where AppKit cannot register an app.
if arguments.first == "--changes" { exit(Changes.run(Array(arguments.dropFirst()))) }
if arguments.first == "--notes" { exit(MainActor.assumeIsolated { Handoff.runNotes(Array(arguments.dropFirst())) }) }
if arguments.first == "--diagram" { exit(DiagramCommand.run(Array(arguments.dropFirst()))) }

// `Plain --pane file.md`: the editor in a terminal pane, with no window. See PaneSession.swift.
if arguments.first == "--pane" { exit(MainActor.assumeIsolated { PaneSession.run(Array(arguments.dropFirst())) }) }

// Plain's plugin for Rex (RexPlugin.swift), and the list it shows (RexFiles.swift): no app.
if arguments.first == "--add-to-rex" { exit(RexPlugin.run(adding: true)) }
if arguments.first == "--remove-from-rex" { exit(RexPlugin.run(adding: false)) }
if arguments.first == "--rex-files" { exit(RexFiles.run(Array(arguments.dropFirst()))) }
// Plain's extension for VS Code and Cursor (CodeApp.swift), and the list it shows: no app.
if let first = arguments.first, let status = CodeApp.run(first) { exit(status) }
if arguments.first == "--list-files" { exit(CodeApp.listFiles(Array(arguments.dropFirst()))) }
// The `plain` command (TerminalCommand.swift), and what it runs: the pane, or the window where there can be none.
if arguments.first == "--add-command" { exit(TerminalCommand.run(adding: true)) }
if arguments.first == "--remove-command" { exit(TerminalCommand.run(adding: false)) }
if arguments.first == "--here" { exit(MainActor.assumeIsolated { TerminalCommand.here(Array(arguments.dropFirst())) }) }
// Plain's hooks in each Claude Code and Codex account (AgentHooks.swift): no app.
if let first = arguments.first, ["--agents", "--add-to-agent", "--remove-from-agent"].contains(first) { exit(AgentHooks.run(arguments)) }

if arguments.first == "--selftest" {
    let unknown = MainActor.assumeIsolated { SelfTest.unknownGroups(in: Array(arguments.dropFirst())) }
    if !unknown.isEmpty {
        print("SELFTEST: unknown group(s): \(unknown.joined(separator: ", "))")
        exit(2)
    }
}

if arguments.first == "--film", let refusal = Film.refusal(Array(arguments.dropFirst())) {
    print(refusal)
    exit(1)
}

let application = NSApplication.shared

// Check commands that need no window: they print and exit.
if let status = Checks.runHeadless(arguments) {
    exit(status)
}

// A check command that is not known must not open the app in its place.
if let first = arguments.first, first.hasPrefix("--"), !["--selftest", "--bench", "--tour", "--film"].contains(first) {
    print("Plain: unknown command \(first). Known: --roundtrip --render --render-shortcuts --dump --check-files --check-styles --check-changes --check-seen --check-merge --check-handoff --check-phone --check-themes --changes --notes --diagram --pane --add-to-rex --remove-from-rex --rex-files --add-to-vscode --remove-from-vscode --add-to-cursor --remove-from-cursor --list-files --add-command --remove-command --here --agents --add-to-agent --remove-from-agent --wait --open --owner --deliver --open-session --send --close-port --record-write --record-stop --wait-turn --bench --selftest --tour --film --feedback")
    exit(2)
}

// The words after a check command are for the check. AppKit would take the ones that look like
// paths for files to open in tabs: not in this run. Nothing is stored, it holds for this process.
if let first = arguments.first, ["--selftest", "--bench", "--tour", "--film"].contains(first) {
    UserDefaults.standard.setVolatileDomain(["NSTreatUnknownArgumentsAsOpen": "NO"], forName: UserDefaults.argumentDomain)
}

// Must exist before the app finishes launching, so it is the shared document controller.
let documentController = DocumentController()
let appDelegate = AppDelegate()
if arguments.first == "--selftest" {
    Checks.running = true
    appDelegate.selfTestGroups = Array(arguments.dropFirst())
}
if arguments.first == "--bench" {
    Checks.running = true
    appDelegate.benchFiles = Array(arguments.dropFirst())
}
if arguments.first == "--tour" {
    // Only in a test Mac, on the dev build, into an empty folder: see Tour.swift.
    if let refusal = Tour.refusal(Array(arguments.dropFirst())) {
        print(refusal)
        exit(2)
    }
    Checks.running = true
    appDelegate.tourArguments = Array(arguments.dropFirst())
}
if arguments.first == "--film" {
    Checks.running = true
    appDelegate.film = MainActor.assumeIsolated { Film(folder: arguments[1], take: arguments.count > 2 ? arguments[2] : nil) }
}
application.delegate = appDelegate
application.run()
