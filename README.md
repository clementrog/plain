<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/icon-dark.png">
  <img src=".github/icon.png" width="112" alt="">
</picture>

# Plain

A light, native Markdown editor for Mac. Read, write, and review what your agents change.

Free and open source. By [Clément Rog](https://clementrog.com).

**[Download Plain](https://github.com/clementrog/plain/releases/latest/download/Plain.zip)** for macOS 26 on Apple Silicon, or try it in your browser at **[plainmac.com](https://plainmac.com)**.

Signed and notarized. Unzip it and drag it to Applications.

![Plain with plan.md open after Claude changed it: the new words on green in the text, and the Review Edits panel beside it listing each change, with Put Back and Keep](plain.png)

## What to use it for

### Brainstorm

Ideas from several agents land in one file. Answer in the text, add your own, and send it back with <kbd>⇧⌘D</kbd>. The next round lands in the same file.

[![Watch the video: a list of 10 ideas from agents in Plain, with an 11th typed under them](assets/brainstorm-film-readme.jpg)](https://youtu.be/zNcBzISVb_M)

[How I brainstorm (good) ideas with AI](https://youtu.be/zNcBzISVb_M), 2 min 34

### Draft

For posts, scripts and emails. Your agent writes the first version. Rewrite one line the way you'd say it, leave notes on the rest, and send it back. Your agent sees what you changed and keeps your words.

## Writing

- Hides Markdown markers until your caret is on them
- Leaves the file exactly as you typed it
- Continues lists, tasks and quotes when you press <kbd>Return</kbd>
- Draws tables. Type `/table`, then <kbd>Return</kbd>, to add one
- Shows local pictures, Excalidraw drawings and videos (`.mov`, `.mp4`) on their own line. Add a caption with `![Alt](shot.png "Login screen")`
- Adds one with `/picture`, `/movie` or `/drawing`, a drop from Finder, or <kbd>⌘V</kbd> with a screenshot. A file from elsewhere is copied next to your note
- Links to another doc when you type `@`
- Opens links like `plan.md:42` at that line
- Opens YAML too
- Saves when you leave the file, never while you type. <kbd>⌘S</kbd> saves at once
- Makes no network requests of its own

Light, dark or as your Mac is, in Plain's own colors or a theme: Graphite, Mineral, Catppuccin, Tokyo Night, Gruvbox or Rosé Pine. Or [make your own](docs/themes.md), share it, and add those of others. [Plain on the iPhone](docs/iphone.md) has the seven too. The few settings there are fit in one small window (<kbd>⌘,</kbd>).

## Working with agents

### Teach your agent

The [Plain skill](skills/plain/SKILL.md) tells your agent how to apply your notes, keep your edits and draw diagrams. Install it with the [GitHub CLI](https://cli.github.com):

```sh
gh skill install clementrog/plain plain --agent claude-code --scope user
```

For Codex, use `--agent codex`. Or copy the `skills/plain` folder into `~/.claude/skills/` or `~/.agents/skills/`.

### Review changes

When an agent rewrites a file, Plain marks what changed since you last read it. New words are underlined in green. A red dash in the margin shows where lines were removed. Click it to put them back.

Press <kbd>⌥⌘R</kbd> to see every change beside your text, or <kbd>⌥⌘G</kbd> to go through them one at a time. Keep each one or put it back.

In YAML, moving a key in or out changes where it belongs. Review Edits shows that change too.

What you last read stays on your Mac.

### Merge edits

Your unsaved edits are safe when an agent writes to the same file. If you changed different words, Plain merges both. If you changed the same words, it shows you both versions and you pick one.

### Leave notes

Select some text, press <kbd>⌥⌘M</kbd> and type. The words get a soft highlight and a small mark, and the note is saved in the file as `<!-- note: … -->`. Click the mark to change it or delete it. Turn on View > Show Notes in Margin to read and edit notes beside the text in a wide window. Then tell your agent "apply my notes".

Choose Edit > Copy Without Notes to copy the selection, or the whole file if nothing is selected. Your notes stay in the file.

### Show your edits

Agents can see what you saved since they last wrote the file and list your notes by line number.

```sh
/Applications/Plain.app/Contents/MacOS/Plain --changes plan.md
/Applications/Plain.app/Contents/MacOS/Plain --notes plan.md
```

### Let agents draw

Put `![Alt](flow.excalidraw "How it works")` alone on a line, with the drawing next to your text. The agent writes it and Plain redraws it as it changes. `Plain --diagram` tells an agent how to write one and shows it what it drew.

```sh
/Applications/Plain.app/Contents/MacOS/Plain --diagram flow.excalidraw out.png
```

### Use Plain as your editor

For git commit messages, and for <kbd>Ctrl-G</kbd> in Claude Code and Codex:

```sh
export EDITOR="/Applications/Plain.app/Contents/MacOS/Plain --wait"
```

### Report a bug

An agent can file one for you:

```sh
/Applications/Plain.app/Contents/MacOS/Plain --feedback
```

## Shortcuts

| Shortcut | Action |
| --- | --- |
| <kbd>⌘K</kbd> | All commands |
| <kbd>⌘S</kbd> | Save |
| <kbd>⌘←</kbd> <kbd>⌘→</kbd> | Switch tabs |
| <kbd>⇧⌘O</kbd> | Go to a section |
| <kbd>⇧Return</kbd> | Plain line break |
| <kbd>⌥⌘M</kbd> | Add a note |
| <kbd>⌃⌘M</kbd> | Show notes in the right margin |
| <kbd>⇧⌘D</kbd> | Send to Agent |
| <kbd>⌥⌘R</kbd> | Review all changes |
| <kbd>⌥⌘G</kbd> | Next change |
| <kbd>⌥⌘Y</kbd> | Keep all changes |

The [manual](docs/manual.md) has the rest.

## Make it your Markdown app

1. In Finder, select a `.md` file
2. Choose File > Get Info
3. Pick Plain under "Open with", then click "Change All…"

## In Rex

Rex is a terminal app. With Plain added to it, you can open a Markdown file in a pane beside Claude or Codex, edit it, leave a note and send it back without leaving the terminal.

To add it, choose Plain > Add Plain to Rex. Or in a terminal:

```sh
/Applications/Plain.app/Contents/MacOS/Plain --add-to-rex
```

Then, beside your agent, press <kbd>⇧⌘M</kbd>, or choose "Open in Plain…" in Rex's palette (<kbd>⇧⌘P</kbd>). You see the Markdown files of the folder your agent works in, newest first. Press <kbd>Return</kbd> to open the first one, or type to find another. In the pane, <kbd>⌃N</kbd> leaves a note, <kbd>⌃G</kbd> sends your edits to the agent and <kbd>⌃Q</kbd> closes it.

For a tab on another Mac, Plain must be in Applications there too.

To remove it, choose Plain > Remove Plain from Rex, or run the same line with `--remove-from-rex`. Your other Rex settings stay as they were.

## In VS Code, Cursor and your terminal

In Plain, open Settings (<kbd>⌘,</kbd>) > Apps and click Add beside VS Code or Cursor. Then, on a Markdown file, press <kbd>⇧⌘P</kbd> and choose "Open in Plain". It opens in a tab beside your code, where you edit, leave notes and save.

Add beside Terminal command gives you `plain notes.md`. In a terminal that shows pictures, such as Ghostty or iTerm2, the file opens right there. In the others, it opens in Plain's window.

Remove takes each one out again. The [manual](docs/manual.md#in-vs-code-cursor-and-other-terminals) has the details.

## Rex and a second Mac

Both are optional. Rex is a terminal app. With it, Send to Agent can type into a Claude session, and open or resume one in a new tab. Without it, an open Codex session still takes messages through `codex queue`.

Sending to another Mac uses SSH and is off by default. The [manual](docs/manual.md) has the setup.

## Build from source

You need Xcode 26.

```sh
./build.sh
```

The app is built into `dist/Plain.app`. To make a separate development build, Plain Dev, run `./build.sh --dev`.

To check your changes:

```sh
./check.sh --no-wait
```

This builds Plain Dev, checks it with the included samples and runs the bridge tests. See `logs/check.log` for the summary and `logs/bridge.log` for the bridge results. To run just the bridge tests, use `swift test --disable-automatic-resolution`.

A full `./check.sh` run uses a test Mac for the window checks. Exit 0 means all checks passed, 1 means a check failed and 3 means the run was incomplete. With `--no-wait` the self-test and speed run are skipped, so a successful quick run exits 3. Pass `--here` only if you want the window checks to use your screen.

You can also embed the editor, PlainKit, in your own Mac app. The [manual](docs/manual.md) shows how. Its API may change before 1.0.

## Problems

[Open an issue](https://github.com/clementrog/plain/issues/new), or use Help > Send Feedback… in Plain. Issues are public, so leave out anything private.

## Contributing

Contributions are welcome. For anything bigger than a small fix, open an [issue](https://github.com/clementrog/plain/issues) first so we can agree on the approach. A pull request should make one change and pass `./check.sh --no-wait`.

## License

[MIT](LICENSE)

## iPhone development

To put the app on your own iPhone, follow [Plain on your iPhone](docs/iphone.md). This part is for changing it.

In Recents, search by folder and file name together. For example, `plain plan` finds `plain/PLAN.md`. Tap More > Share to send the current copy with or without notes. If a file changes or becomes read-only while you're writing a note, the sheet keeps your text so you can copy it.

The iOS 26 app uses the local PlainKit package. Run `ios/bin/build` with Xcodegen installed. It generates the Xcode project and runs hosted tests headlessly on a simulator named `Plain iphone-core`. Set `PLAIN_SIMULATOR='platform=iOS Simulator,id=UDID'` to use your isolated device. Do not open Simulator.app for these checks. Run the iPhone and bridge tests separately as both use port 7494. The iPhone tests also take 7495 to 7497, for made-up Macs: one that answers as below, one that never answers, and an older one.

To pair a Mac, tap the gear, then Add a Mac, and scan its code or paste it. The code is one line, `plain://pair?v=1&name=<the Mac's name>&host=<its tailnet name>&port=7492&token=<its token>`, each value percent-encoded. The phone asks the Mac first and keeps the code only if it answers. Settings then shows each Mac as Connected, Not reachable or Needs the new code, asked each time it opens: `GET /v1/folders` gives the folders the Mac opens (a Mac with an older bridge has none to list), and only a 401 "Wrong token." means a new code. The font and size of notes are in Settings too.

Build the Mac file bridge with `swift build --product plain-bridge`. It listens only on `127.0.0.1:7493` and accepts Markdown and YAML files in the folders added in Settings > iPhone, none at first. Every request checks the Tailscale host, owner login and pairing token. Recents includes up to 5,000 files changed in 14 days. Source files are written only after an explicit Save with a matching content hash. Send to Agent on the phone (a file from a Mac only) saves first, then asks the bridge, which checks the file is still the saved version and runs the installed Plain's `--send`: the same session and message as ⇧⌘D, with the Mac's reason when it cannot send. Each tap carries an id, so a retry never sends twice.

The phone shows the pictures, Excalidraw drawings and local movies beside a note from a Mac through one more route, `GET /v1/asset?doc=<the note>&path=<the file, from the note's folder>`. It keeps every check above and adds its own:

- Read only, and only for a note the phone could open at that moment: the same allowed folders, and the note must still be there.
- Only a regular file beside the note or under its folder. No `..`, no absolute path, no hidden name, no symbolic link anywhere on the way (`O_NOFOLLOW_ANY`), no folder listing.
- Only the kinds the phone renders: PNG, JPEG, GIF, WebP, HEIC, TIFF, BMP, PDF, `.excalidraw`, `.mov`, `.mp4` and `.m4v`. Anything else, a Markdown file too, is refused.
- A `Range` header is required and an answer holds 4 MiB at most, so no movie is ever read whole into memory. A picture or drawing over 20 MB is refused with its size (413).
- Each answer carries an `ETag` of the file's size, date and identity. The phone asks for the rest of a file with `If-Match`, so a file replaced on the way is never mixed with its older bytes, and checks a file it has with `If-None-Match`.
- One asset is read at a time, apart from saves and the other routes.

The phone keeps each picture or drawing it fetched whole in its Caches folder, for that Mac, note and path, 200 MB in all, and checks it with `If-None-Match` on the next open. It plays a movie from the Mac piece by piece without storing it.

Settings > iPhone on the Mac turns it on and off. The app carries the bridge in `Contents/Helpers/plain-bridge`, and `Sources/Plain/PhoneBridge.swift` is what stands behind the tab:

- On: a copy of the bridge goes to `~/Library/Application Support/PlainBridge/` and runs as the LaunchAgent `com.clementrog.plain-bridge`, so it goes on with Plain closed and after a restart. `tailscale serve --bg --https=7492 http://127.0.0.1:7493` passes the iPhone on to it, with the owner's login in a header. Keep Funnel off.
- Off: the agent, its file and the copy go, and so does that one line of Tailscale Serve. The pairing token and the list of folders stay, for the next time.
- After an update, Plain puts its own bridge in place of the older one the next time it starts.
- The folders are in `folders.json` beside the token. The bridge reads them, and the token, for each request. A list that is gone or cannot be read opens nothing.
- `GET /v1/folders` answers `{"folders":["~/projects","~/clients"]}`, in the Mac's order.
- The code the iPhone scans is `plain://pair?v=1&name=<the Mac's name>&host=<its tailnet name>&port=7492&token=<token>`, each value percent-encoded.

`plain-bridge --token` prints the pairing token, and `--new-token` makes another, which counts from the next request on. Plain Dev never touches the bridge of the Mac it runs on.

For the simulator harness only, `plain-bridge --loopback-test owner@example.test` uses the identity `127.0.0.1:7493`. Token and login checks remain enabled. The LaunchAgent never passes this flag. Bridge tests create temporary files and use this loopback identity without reading or writing personal documents.
