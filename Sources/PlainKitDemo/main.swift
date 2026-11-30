import AppKit
import PlainKit

// A small Mac app that embeds Plain's editor: one window, the view, editable, and a line under it
// that says when the text changed. The sample is shown with what changed since an older version of
// it: Changes > Next Change (⌥⌘]) goes from one to the next, Mark as Seen clears them. `PlainKitDemo --check out.png` runs the same window with no
// screen and no keyboard: it checks the view through what a host can reach and draws it to a PNG.

let sample = """
# PlainKit demo

This window is **one view** from PlainKit, with *hidden markers*, `code` and a [link](https://example.com).

- A bullet
  - and one under it
- [ ] A task
- [x] A done task

| Name | What it does |
|---|---|
| Format | Bold ⌘B, Italic ⌘I, headings ⌥⌘1 |
| Table | Insert Table ⌥⌘T, Tab to the next cell |

> A quote, with a bar down its side.<!-- note: a note for an agent: Notes > Add Note (⌥⌘M) writes one -->

```swift
let editor = PlainEditorView()
editor.text = "# Hello"
```

"""

/// An older version of the sample: the view shows what changed since.
let baseline = sample
    .replacingOccurrences(of: "with *hidden markers*, `code`", with: "with `code`")
    .replacingOccurrences(of: "- [x] A done task\n", with: "")
    .replacingOccurrences(of: "Bold ⌘B, Italic ⌘I, headings ⌥⌘1", with: "Bold ⌘B and Italic ⌘I")
    + "\nA closing line that was removed.\n"

final class Demo: NSObject, NSApplicationDelegate {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 640),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    let editor = PlainEditorView()
    let status = NSTextField(labelWithString: "")
    var changes = 0
    var edited = "Not edited yet"

    /// What the line under the view says: the last edit, and how many changes the view shows.
    func updateStatus() {
        status.stringValue = "\(edited) · \(editor.changeCount) changes since the older version"
    }

    override init() {
        super.init()
        window.title = "PlainKit Demo"
        window.isReleasedWhenClosed = false
        editor.text = sample
        editor.baseline = baseline
        editor.onChangesChange = { [unowned self] in updateStatus() }
        editor.onTextChange = { [unowned self] in
            changes += 1
            edited = "Text changed \(changes) times, \(editor.text.count) characters"
            updateStatus()
        }
        editor.onLinkClick = { [unowned self] destination in
            edited = "⌘-click on a link to \(destination)"
            updateStatus()
        }
        updateStatus()
        status.textColor = .secondaryLabelColor
        let content = NSView()
        for view in [editor, status] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            editor.topAnchor.constraint(equalTo: content.topAnchor),
            editor.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            editor.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            status.topAnchor.constraint(equalTo: editor.bottomAnchor, constant: 6),
            status.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            status.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -16),
            status.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),
        ])
        window.contentView = content
        window.initialFirstResponder = editor.documentView
    }

    static func mainMenu() -> NSMenu {
        let main = NSMenu()
        func add(_ menu: NSMenu) {
            let item = NSMenuItem()
            item.submenu = menu
            main.addItem(item)
        }
        let app = NSMenu(title: "PlainKit Demo")
        app.addItem(withTitle: "Quit PlainKit Demo", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        add(app)
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        add(edit)
        // The menus that come with the view: ⌘B, ⌥⌘T, ⌥⌘M and the rest work in this app.
        add(PlainEditorView.formatMenu())
        add(PlainEditorView.tableMenu())
        add(PlainEditorView.notesMenu())
        // What changed: the actions go up the responder chain to the view.
        let changes = NSMenu(title: "Changes")
        changes.addItem(withTitle: "Next Change", action: #selector(PlainEditorView.nextChange(_:)), keyEquivalent: "]")
            .keyEquivalentModifierMask = [.command, .option]
        changes.addItem(withTitle: "Previous Change", action: #selector(PlainEditorView.previousChange(_:)), keyEquivalent: "[")
            .keyEquivalentModifierMask = [.command, .option]
        changes.addItem(withTitle: "Mark as Seen", action: #selector(Demo.markAsSeen(_:)), keyEquivalent: "")
        add(changes)
        return main
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// The marks go: the text as it is now is the new baseline.
    @objc func markAsSeen(_ sender: Any?) {
        editor.baseline = editor.text
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

// MARK: The check, with no screen

/// Lets queued work run: the view styles the text again just after an edit.
func settle() { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2)) }

func check(_ png: String) -> Int32 {
    var failed = 0
    func expect(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        print(ok ? "PASS  \(name)" : "FAIL  \(name)  -- \(detail())")
        if !ok { failed += 1 }
    }
    let demo = Demo()
    let editor = demo.editor
    // Laid out at its size, never shown.
    demo.window.layoutIfNeeded()
    settle()
    guard let textView = editor.documentView as? NSTextView else {
        print("FAIL  the view holds no text view")
        return 1
    }
    expect("the text is the sample, as given", editor.text == sample)
    expect("the view is editable", editor.isEditable)
    expect("it shows 4 changes since the older version, and says so",
           editor.changeCount == 4 && demo.status.stringValue == "Not edited yet · 4 changes since the older version",
           "\(editor.changeCount) changes, \(demo.status.stringValue)")

    // Drawn to a PNG: hidden markers, bullets, boxes, the table as a grid, the quote bar, the code block.
    settle()
    var wrote = false
    if let rep = editor.bitmapImageRepForCachingDisplay(in: editor.bounds) {
        editor.cacheDisplay(in: editor.bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) {
            wrote = (try? data.write(to: URL(fileURLWithPath: png))) != nil
        }
    }
    expect("drawn to \(png), \(Int(editor.bounds.width))x\(Int(editor.bounds.height)) pt", wrote)

    // From the top, Next Change from the menu goes to the first change, and marks never change the text.
    textView.setSelectedRange(NSRange(location: 0, length: 0))
    let next = Demo.mainMenu().items.compactMap(\.submenu).first { $0.title == "Changes" }?.items.first
    // From the text view with the keyboard, up the responder chain, as the menu item's action goes.
    if let next, let action = next.action { _ = textView.tryToPerform(action, with: next) }
    expect("Changes > Next Change goes to the first change",
           textView.selectedRange().location == (sample as NSString).range(of: "*hidden markers*, ").location
           && editor.text == sample, "caret \(textView.selectedRange().location)")
    demo.markAsSeen(nil)
    expect("Mark as Seen clears the marks", editor.changeCount == 0 && editor.text == sample
           && demo.status.stringValue.hasSuffix(" · 0 changes since the older version"), demo.status.stringValue)
    textView.setSelectedRange(NSRange(location: 0, length: 0))

    // The note in the sample is read, and Notes > Next Note, from the menu that comes with the view, goes to it.
    expect("the sample's note is read", editor.notes == ["a note for an agent: Notes > Add Note (⌥⌘M) writes one"], "\(editor.notes)")
    let nextNote = Demo.mainMenu().items.compactMap(\.submenu).first { $0.title == "Notes" }?.items.first { $0.title == "Next Note" }
    if let nextNote, let action = nextNote.action { _ = textView.tryToPerform(action, with: nextNote) }
    expect("Notes > Next Note goes to it", textView.selectedRange().location == (sample as NSString).range(of: "<!-- note:").location
           && editor.text == sample, "caret \(textView.selectedRange().location)")
    textView.setSelectedRange(NSRange(location: 0, length: 0))

    // Typing is reported, and only changes what was typed.
    let end = (sample as NSString).length
    textView.setSelectedRange(NSRange(location: end, length: 0))
    textView.insertText("typed", replacementRange: textView.selectedRange())
    settle()
    expect("typing is reported", demo.changes == 1, "\(demo.changes) changes")
    expect("typing changes only what was typed", editor.text == sample + "typed")
    expect("the line under the view says so", demo.status.stringValue.hasPrefix("Text changed 1 times"), demo.status.stringValue)
    textView.undoManager?.undo()
    settle()
    expect("undo is reported and takes the typing back", demo.changes == 2 && editor.text == sample, "\(demo.changes) changes")

    // The Format menu that comes with the view: Bold on a selected word.
    let word = (sample as NSString).range(of: "bullet")
    textView.setSelectedRange(word)
    let bold = PlainEditorView.formatMenu().items.first { $0.title == "Bold" }
    expect("Format > Bold is ⌘B", bold?.keyEquivalent == "b" && bold?.keyEquivalentModifierMask == [.command])
    if let bold, let action = bold.action { NSApp.sendAction(action, to: textView, from: bold) }
    settle()
    expect("Format > Bold makes the word bold", editor.text.contains("A **bullet**"))
    textView.undoManager?.undo()
    settle()
    expect("and ⌘Z takes it back", editor.text == sample)

    // Tab in a table goes to the next cell and types nothing.
    let cell = (sample as NSString).range(of: "| Format").location + 2
    textView.setSelectedRange(NSRange(location: cell, length: 0))
    textView.insertTab(nil)
    let nextCell = (sample as NSString).range(of: " Bold ⌘B, Italic ⌘I, headings ⌥⌘1 ")
    expect("Tab in a table goes to the next cell", editor.text == sample && NSLocationInRange(textView.selectedRange().location, nextCell),
           "caret \(textView.selectedRange().location), cell \(nextCell)")

    // `/table` then Return makes a table.
    editor.text = "/table"
    textView.setSelectedRange(NSRange(location: 6, length: 0))
    textView.insertNewline(nil)
    settle()
    expect("/table then Return makes a table", editor.text.hasPrefix("|") && editor.text.contains("---"), editor.text)

    // Table > Insert Table from the menu that comes with the view.
    editor.text = "Text\n"
    textView.setSelectedRange(NSRange(location: 5, length: 0))
    let insert = PlainEditorView.tableMenu().items.first { $0.title == "Insert Table" }
    expect("Table > Insert Table is ⌥⌘T", insert?.keyEquivalent == "t" && insert?.keyEquivalentModifierMask == [.command, .option])
    if let insert, let action = insert.action { NSApp.sendAction(action, to: textView, from: insert) }
    settle()
    expect("Table > Insert Table makes a table", editor.text.hasPrefix("Text\n\n|") && editor.text.contains("|---|"), editor.text)

    // Setting the text forgets the undo steps of the old one.
    textView.insertText("x", replacementRange: NSRange(location: 0, length: 0))
    expect("typing leaves a step to undo", textView.undoManager?.canUndo == true)
    editor.text = "New text\n"
    expect("after setting the text there is nothing to undo", textView.undoManager?.canUndo == false)

    // Each view has its own undo steps: setting the text of one leaves another's alone, and the
    // window's. Edit > Undo goes to the view with the keyboard.
    let other = PlainEditorView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
    demo.window.contentView?.addSubview(other)
    let otherView = other.documentView as! NSTextView
    otherView.insertText("kept", replacementRange: NSRange(location: 0, length: 0))
    editor.text = "Another text\n"
    expect("setting one view's text keeps another view's undo steps", otherView.undoManager?.canUndo == true)
    expect("and its undo steps are its own, not the window's",
           otherView.undoManager !== demo.window.undoManager && demo.window.undoManager?.canUndo != true)
    let undoItem = NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
    expect("the view answers Edit > Undo", otherView.responds(to: Selector(("undo:")))
           && (otherView as NSMenuItemValidation).validateMenuItem(undoItem) && undoItem.title == "Undo Typing", undoItem.title)
    NSApp.sendAction(Selector(("undo:")), to: otherView, from: undoItem)
    expect("Edit > Undo takes the other view's typing back", other.text.isEmpty, other.text.debugDescription)
    other.removeFromSuperview()

    // YAML: Tab types two spaces, Format is off.
    editor.mode = .yaml
    editor.text = "key:\n"
    textView.setSelectedRange(NSRange(location: 5, length: 0))
    textView.insertTab(nil)
    expect("in YAML Tab types two spaces", editor.text == "key:\n  ", editor.text.debugDescription)
    if let bold {
        expect("in YAML Format > Bold is off", !(textView as NSMenuItemValidation).validateMenuItem(bold))
    }

    // Read only: nothing can be typed, Format is off.
    editor.mode = .markdown
    editor.isEditable = false
    let before = editor.text
    textView.insertText("no", replacementRange: NSRange(location: 0, length: 0))
    expect("read only, typing changes nothing", editor.text == before)
    if let bold {
        expect("read only, Format > Bold is off", !(textView as NSMenuItemValidation).validateMenuItem(bold))
    }

    // The font, for every view of the app.
    PlainEditorView.font = .systemSans
    expect("the font is System Sans", PlainEditorView.font == .systemSans && editor.text == before)
    PlainEditorView.font = .systemMono

    print(failed == 0 ? "DEMO CHECK: all passed" : "DEMO CHECK: \(failed) failed")
    return failed == 0 ? 0 : 1
}

let arguments = Array(CommandLine.arguments.dropFirst())
let application = NSApplication.shared
if arguments.first == "--check" {
    // No Dock icon, no window on screen, no keyboard.
    application.setActivationPolicy(.prohibited)
    exit(check(arguments.count > 1 ? arguments[1] : "PlainKitDemo.png"))
}
application.setActivationPolicy(.regular)
application.mainMenu = Demo.mainMenu()
let delegate = Demo()
application.delegate = delegate
application.run()
