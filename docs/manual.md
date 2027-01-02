# Plain manual

## Build

Run `./build.sh` with Xcode 26 to make `dist/Plain.app`, signed ad hoc. Run `./build.sh --dev` to make `dev/Plain.app` instead. Plain Dev has its own bundle ID and leaves file associations alone. The build fetches Apple's `swift-markdown` 0.9.0 and its `swift-cmark` dependency.

Both builds record the full git commit as `PlainBuildCommit` in the app's `Contents/Info.plist`. `PlainBuildDirty` shows whether there were uncommitted changes, including new files.

The Mac app icon is `Resources/Plain.icon`; the iPhone's is `ios/Plain/PlainPhone.icon`. Xcode's `actool` compiles its PNG layers into `Assets.car` and `Plain.icns`. To edit the icon, open the document in Icon Composer.

Plain makes no network requests of its own unless you configure [another Mac](#send-to-another-mac), which it reaches over SSH. With [your files on your iPhone](#your-files-on-your-iphone) turned on, a helper answers your iPhone over Tailscale. ⌘-clicking a web link opens it in your browser.

## Try it without making it the default

```
open -a /Applications/Plain.app some-file.md
```

Or drop a file on `/Applications/Plain.app` in Finder. If you built Plain from source, use the path to the app you built. Your default app for `.md` stays what it was.

## Make it the default, and go back

In Plain, choose Settings… (⌘,) and click Use Plain beside Markdown files or YAML files. macOS asks you to confirm. Or in Finder:

1. In Finder, select any `.md` file and choose File > Get Info.
2. Under "Open with", pick Plain. If it is not in the list, choose Other… and pick `/Applications/Plain.app`.
3. Click "Change All…" and confirm.

To go back, do the same and pick your previous app. `.markdown` files follow the same choice.

For YAML, do the same on a `.yml` file. `.yaml` files are the same type for macOS and follow the same choice. To go back, pick your previous YAML editor.

The choice points at the app where it is. If you move `Plain.app`, do the steps again. Rebuilding in the same place keeps the choice.

If a script sets the default through Launch Services, open the app once before running it. macOS ignores the change for apps that have never been launched.

## Use Plain as your editor

`Plain --wait file` opens the file in a tab of the Plain that runs, or starts it, brings Plain to the front, and waits. It returns once you close the tab (⌘W), and the app that was in front, your terminal, comes back to the front. Put these two lines in `~/.zshrc`:

```sh
export EDITOR="/Applications/Plain.app/Contents/MacOS/Plain --wait"
export VISUAL="$EDITOR"
```

Use the path to your copy of Plain if it is installed elsewhere.

- **git** uses it for commit messages, `git rebase -i` and the rest: type the message, ⌘S, ⌘W. To use it only in git, `git config --global core.editor "<the same line>"` instead. Plain never saves these tabs by itself: close one and choose Don't Save, and the message stays git's own template, so git stops the commit.
- **Claude Code**: Ctrl-G edits the prompt in Plain. It hands over `claude-prompt-<id>.md`, in its temp folder.
- **Codex**: Ctrl-G edits the draft in Plain. It hands over `~/.codex/editor/.tmp<id>.md`.

Both hand over a Markdown file, so the prompt shows as Markdown. git's files (`COMMIT_EDITMSG`, `git-rebase-todo`) have no `.md` name and are shown as typed, as YAML is: a `#` comment line stays a comment, and Format and Table are off.

- Several files: `Plain --wait a.md b.md` returns once every one of their tabs is closed. A file already open is not opened twice: it waits on that tab.
- A path that does not exist is made empty first, and opens as that file.
- It returns with exit 0 when the tabs are closed, saved or not, or when Plain quits. A file Plain refuses (not UTF-8) gets Plain's message, and the command prints it and exits 1. Ctrl-C stops the command and leaves the tab open.
- Plain Dev's command waits on Plain Dev, and Plain's on Plain: they never answer each other.
- An agent that runs `git commit` without `-m`, or `git rebase -i`, now waits on Plain too, until you close the tab. Agents usually pass `-m`; `GIT_EDITOR=true` keeps one from waiting.

## Settings

Plain > Settings… (⌘,), or Settings… in ⌘K. What you change applies at once, to every tab.

| Tab | What is there |
|---|---|
| General | The [font](#font) and its size, [light or dark and the theme](#colors), the contents card, the notes in the margin: the View menu has them too. Whether Plain opens Markdown and YAML files |
| Agents | Each Claude Code and Codex account Plain finds, with [its state](#send-to-agent-the-hook) and Set Up, or "…" to remove Plain or show the file in Finder. [Your other Mac](#send-to-another-mac) |
| Apps | Rex, VS Code and Cursor, when they are on this Mac: add Plain to each, or take it out. The [`plain` command](#in-vs-code-cursor-and-other-terminals) for your terminal |
| iPhone | [This Mac's files on your iPhone](#your-files-on-your-iphone): on or off, the code to scan, the folders |

When something could not be done, the reason is under the group.

## In VS Code, Cursor and other terminals

In Settings > Apps, click Add beside VS Code or Cursor. Then, on a Markdown file, press ⇧⌘P and choose Open in Plain: the file opens in Plain's own editor, in a tab beside your code. From any other file, you get a list of the Markdown files in your folder, newest first. Right click on a Markdown file in the Explorer has Open in Plain too.

In that tab, ⌃S saves, ⌃N leaves a note and ⌃W closes it. VS Code keeps most ⌘ shortcuts for itself.

Plain goes in as a small extension, and Add does not touch your settings file. Plain draws its page as a picture in the editor's terminal, and the extension turns terminal pictures on for as long as it is there. If your own settings turn them off, it asks before it turns that one on, and it stays on. Remove takes the extension out; a window that is open keeps the command until you restart the editor. VS Code has to be 1.110 or newer. Cursor is made from VS Code and its terminal can show the same pictures, but Plain has not been tried in Cursor's own window yet.

For other terminals, click Add beside Terminal command, then type `plain notes.md` in a new one. In Rex, Ghostty, cmux, iTerm2 and WezTerm the file opens in that split, and ⌃Q closes it. In a terminal that shows no pictures, it opens in Plain's window.

## Your files on your iPhone

[Plain on the iPhone](iphone.md) opens and saves the files of your Mac over [Tailscale](https://tailscale.com), a private network between your own devices. Install Tailscale on both and sign in to the same account. Then, in Settings > iPhone, turn on "Open this Mac's files on your iPhone", add the folders it can open with Add Folder…, and scan the code with Plain on the iPhone. The first time, Tailscale may want a yes on its own page: Plain gives you the button.

- It goes on with Plain closed and after a restart, while the Mac is awake and Tailscale is on. macOS lists it in System Settings > General > Login Items & Extensions.
- Your iPhone can open the Markdown and YAML files in the folders you add there, with the pictures and movies beside them, and nothing else. Add Folder… and "…" > Remove count at once. For a folder in Documents, Desktop or iCloud Drive, macOS may ask you to allow it.
- Anyone who has the code and is signed in to your Tailscale account can open these files. New Code… makes another: the old one stops at once, and each iPhone scans the new one.
- Off, nothing listens, and Tailscale passes nothing on to Plain. What else you share with Tailscale stays as it was. Turned off while Tailscale itself is off, its port 7492 stays and leads nowhere. Plain takes it out within a minute of Tailscale being on, also when Plain is closed. Turned on again, your iPhone is still paired.
- Plain on the iPhone has [light, dark and the same themes](#colors) in its own Settings, under Colors, and four [fonts](#font) under Text.
- Turn it off before you delete Plain: what answers your iPhone is a program of its own.

## Send to Agent: the hook

Settings > Agents does this for you, and so does `Plain --add-to-agent ~/.claude` in a terminal. Plain finds each Claude Code and Codex account in your home folder (`~/.claude`, `~/.claude-work`, `~/.codex`…), once that agent has been used there, and adds the two entries below to its file. Everything else in the file stays as it is, and a copy from before is kept in `~/Library/Application Support/com.clementrog.plain/Agents/`. An entry that already runs a copy of Plain on every write is left alone, and one whose Plain is gone is put right. Then, for Codex, type `/hooks` in Codex and trust both: Codex skips a hook until you do, and asks again when it changes or moves in the file.

`Plain --agents` says where each account stands:

| It says | What it means |
|---|---|
| Ready | Both entries are there, run a Plain that is on this Mac, and run on every write. For Codex, you trusted them |
| Almost ready | They are there, with one thing left to do, which it names |
| Not set up | One is missing, is there twice, runs on some writes only, or runs a Plain that is gone |
| Needs Rex | Claude Code is set up, but Rex is not on this Mac |
| Cannot be set up | The file cannot be read, and Plain leaves it alone. It says why |

Rex is an optional terminal app. Sending to Claude and opening or resuming a session in a new tab require it.

To do it by hand instead: each agent runs `Plain --record-write` after it writes a file. Add it to the configuration directory of each agent you use. The defaults are `~/.claude` and `~/.codex`. Use the path to your copy of Plain.

Claude Code, in `settings.json` under `"hooks"`:

```json
"PostToolUse": [
  { "matcher": "Edit|Write|MultiEdit|Bash",
    "hooks": [{ "type": "command", "command": "/Applications/Plain.app/Contents/MacOS/Plain --record-write claude", "timeout": 5 }] }
]
```

Codex, in `hooks.json` under `"hooks"`, then `/hooks` in Codex to trust it (Codex skips a new hook until then):

```json
"PostToolUse": [
  { "matcher": "^apply_patch$",
    "hooks": [{ "type": "command", "command": "/Applications/Plain.app/Contents/MacOS/Plain --record-write codex", "timeout": 5 }] }
]
```

Merge each into the `PostToolUse` list already there.

`Bash` is for the files Claude writes through its shell. Plain records a Markdown or YAML file that the command names and that changed while the command ran, so a file Claude only reads is not recorded. It misses a file the command does not name, such as one a script or `*.md` picks, a file only moved, and a write by a command that ends with an error or runs in the background.

Each agent also runs `Plain --record-stop` at the end of each turn, so the tab stops showing it at work when it answers without writing the file. Same accounts, under `"Stop"` (Codex: then `/hooks` again to trust it):

```json
"Stop": [
  { "hooks": [{ "type": "command", "command": "/Applications/Plain.app/Contents/MacOS/Plain --record-stop claude", "timeout": 5 }] }
]
```

For Codex, the same with `--record-stop codex`. Merge it into the `Stop` list already there. It appends one line per turn to `stops.jsonl` beside `writers.jsonl`: the session, its transcript and the transcript's size then. When the turn's last message links to Markdown or YAML files (`file://` links, absolute paths as a link's target or in a code span), it also adds one line per file of the session's own repository to `links.jsonl`: a file written in a way the write hook misses has no write record, and the link says which session it is. Plain adds a line there for each send too. After an agent's next edit of a `.md` file, `tail -1 ~/Library/Application\ Support/com.clementrog.plain/Handoff/writers.jsonl` shows its line.

## Send to another Mac

Sending to another Mac is off by default. With Plain installed in `/Applications` on both Macs, choose Add… in Settings > Agents, under Your other Mac. Give the name Plain should show, the SSH host, and the exact Rex folder name when it is not the Mac's name (Rex writes a dash for a space: `Mac-Studio`). Settings then says whether SSH gets in: Connected, or Not reachable. The same in a terminal:

```sh
defaults write com.clementrog.plain OtherMac -dict host studio name "Mac Studio" rex studio
```

Plain treats a file as remote when it is inside `~/.cache/rex-remote/<rex>/` or is a tagged download inside `~/Downloads/Rex/rex-<rex>/`. The folder name must match the setting. SSH needs to work without a password prompt.

Plain sends the handoff over SSH to the Mac that owns the file. It saves the handoff there and delivers it in the original folder. Opening a tagged download asks the other Mac to sync the original. Sync requires `~/bin/rex-float`, a script you install separately from Plain on the other Mac. Without it, the download stays a local copy. The download tab closes once the synced copy opens, unless you edited it. If the sync cannot start, the tab says your saves are local. Send to Agent does not send edits from a one-way download.

For a file in this Mac's home folder whose text no session here is known to have made, Plain asks the other Mac's Plain whether a session there made that very text at the same path. It sends only the path and a fingerprint of the text. If so, that session gets the line, which says the file is on this Mac and how to reach it over SSH. The next sends of that file go to the same session, also when you open the file through its synced copy on the Mac that session runs on. The other Mac needs its own `OtherMac` setting, naming this one. With no answer to the question, Plain goes on as if there were no other Mac. When the answer to the send itself is lost, Plain says the session may have got it and opens nothing.

To turn this off, choose Remove in its "…" menu, or run `defaults delete com.clementrog.plain OtherMac`.

## Font

Settings > General > Font opens a menu of the fonts on your Mac, each name in its own font: System Sans, System Mono (the default), System Serif and System Rounded, then every family by name. Type a part of a name to find it, move with the arrows, and press Return or click to choose. View > Font has the same four, the one you chose, and More Fonts…, which opens that menu. Fonts without Latin letters are not listed. If you remove the font you chose from the Mac, Plain uses System Mono, and goes back to yours when it is there again at launch.

View > Bigger (⌘+ or ⌘=), Smaller (⌘-) and Actual Size (⌘0) change the size of the text, in these steps: 11, 12, 13, 14, 15, 16, 18, 20 or 24 pt, 13 by default. The keys go by the character they type, so they are the same on a French keyboard, and ⌘0 is also the key with 0 on it (à). Both choices apply to every tab at once, change nothing in the text, keep each tab's line at the top and selection, and are kept for the next launch. At 13 pt a level 1 heading is 21 pt, level 2 17 pt, level 3 15 pt, levels 4 to 6 13 pt and bold. Everything measured from the text follows its size: the line height (20 pt at 13), the room above headings and between list items, the padding of table rows, the inset of code, and the column, still 80 characters. Code, front matter and HTML blocks stay in System Mono, and so do list markers, quote markers and table pipes, so that wrapped lines and table columns line up in every font. With a monospaced font, such as Menlo, they are in that font too. A font without a bold or an italic has its plain letters thickened or slanted.

On the iPhone, Settings > Font has the system's four: System Sans (the default), System Mono, System Serif and System Rounded. A theme may bring a font of its own. It shows when you pick the theme, and a font you pick after that wins until you pick another theme.

## Colors

View > Appearance has Automatic, which is light or dark as your Mac is, Light and Dark. View > Theme has Plain, its own colors, and six more: Graphite, Mineral, [Catppuccin](https://catppuccin.com), [Tokyo Night](https://github.com/folke/tokyonight.nvim), [Gruvbox](https://github.com/morhetz/gruvbox) and [Rosé Pine](https://rosepinetheme.com), each light and dark. Both are in Settings > General too, where Theme shows each one as a small picture to click; the arrow keys try them one by one. Yours come after the seven. A choice applies to every tab and window at once, leaves the text, your place and undo as they are, and is kept for the next launch.

A theme colors the page, the title row, the changes, the notes, the cards and the lists. Settings and macOS's own panels keep the Mac's look. Pictures and drawings keep their own colors. The font stays yours, unless the theme has one of its own: then that one shows, until you pick a font or a theme without one. In Rex and other terminals, Plain keeps the terminal's colors.

Under the pictures in Settings, New Theme… opens a window to make your own, Add from File… adds a `.plaintheme` file, and Browse Themes opens [plainmac.com/themes](https://plainmac.com/themes). With one of yours on, "…" beside it has Edit…, Share…, Submit to plainmac.com…, Show in Finder and Delete. A double-click on a `.plaintheme` file, or an "Add to Plain" link, shows the theme and asks before it is added. [Themes](themes.md) says how to make one, share it and send it in, with every key of the file.

On the iPhone, Settings > Colors has the same two choices. Theme opens a page with a short note in the theme's colors over the list: a tap applies one at once, in the open note too. There a theme also colors the list of files and Plain's own Settings. iOS's own sheets, the camera and the keyboard keep their look, light or dark as chosen. Each iPhone keeps its own choice, apart from the Mac's.

To add a theme on the iPhone, open its `.plaintheme` file from AirDrop, Files or another app, or tap a theme's link. Plain shows it in light and dark, with its maker's name, and asks before it adds it. The Theme page lists yours after Plain's own: swipe one to delete it. Browse Themes opens [plainmac.com/themes](https://plainmac.com/themes), and Add from Files picks a file.

Each theme but Plain's own is a file, in `themes/` for those of the app. Words that would be hard to read, under a contrast of 4.5 to 1, are made darker on a light page or lighter on a dark one.

## Shortcuts

The ? at the right of the title bar, or ⌘/ (Help > Keyboard Shortcuts), shows every shortcut in one list, read from the menus.

| Keys | What they do |
|---|---|
| ⌘← and ⌘→ | Previous and next tab |
| ⌃⇧Tab and ⌃Tab | Previous and next tab |
| ⌘1 to ⌘8 | Go to that tab |
| ⌘9 | Go to the last tab |
| ⌃A and ⌃E | Start and end of the line |
| ⌘⇧← and ⌘⇧→ | Select to the start and end of the line |
| ⌘N, ⌘O, ⌘W | New tab, open a file, close the tab |
| ⌘, | [Settings](#settings) |
| A tab's ×, or "+" after the last tab | Close that tab, open a new one |
| ⌘S, ⇧⌘S | Save, save as |
| ⌃⌘R, or a double-click on the tab's name | Rename the file (File > Rename…) |
| ⌘F, ⌘G, ⇧⌘G | Find, next match, previous match |
| ⌘-click on a link | Open it |
| ⌘+ or ⌘=, ⌘-, ⌘0 | Bigger, smaller, actual size of the text (View menu) |
| ⇧⌘O | Go to a section (Edit > Go to Section…): the headings in the ⌘K panel, typing completes in grey, ⇥ takes it, Return or a click goes |
| ⌥⌘G and ⌥⇧⌘G | The next and the previous change since you last saw the file, with its review bar (Edit menu) |
| ⌥⌘Y | Keep All Changes: clear the marks of what changed (Edit menu) |
| ⇧⌘D | Send to Agent: save and hand your changes and notes to the agent session (File menu) |
| `/` at the start of a line | Insert a block: type to filter, ↑ ↓ then Return, or click |
| `/table` then Return | Make an empty table on that line |
| `/picture`, `/movie`, `/drawing` then Return | Choose a file and show it on that line |
| Return in a quote, list item or task | Next line with the same `>` or marker (next number, empty box); on an empty one, step out. A numbered list counts by one again |
| Tab and ⇧Tab on a list item, or on several selected | One level in or out, with the lines nested under them. A numbered list counts by one again |
| ⌘⌫ at the end of a list item or task | Delete the row |
| Deleting, cutting or pasting lines of a numbered list | The list counts by one again, from its first item's number |
| Return after an opening ```` ``` ```` | An empty line and the closing fence |
| ⇧Return | A plain line ending, no markers |
| ⌥⌘T | Insert a table (Table menu) |
| Tab and ⇧Tab in a table | Next and previous cell. Tab in the last cell adds a row |
| ⌥⌘↑ and ⌥⌘↓ in a table | Add a row above or below |
| ⌥⌘← and ⌥⌘→ in a table | Add a column to the left or right |
| ⌥⌘⌫ and ⌥⇧⌘⌫ in a table | Delete the row, delete the column |
| ⌥⌘L in a table | Line up its columns in the file |
| ⌥⌘S | Save all tabs |
| ⌘B, ⌘I | Bold, italic |
| ⇧⌘X, ⇧⌘C | Strikethrough, code |
| ⌘K | Every Format and Table command in one list, and Send My Edits to the agent first: type to filter, Return runs it (Format > Command…) |
| ⌃⌘S | Show or hide the contents card (View > Show Contents) |
| ⇧⌘K | Make a link (to the address copied, if there is one) |
| ⌘Return on a link | Open it |
| ⌥⌘1 to ⌥⌘6, ⌥⌘0 | Heading 1 to 6, back to plain text |
| ⇧⌘8, ⇧⌘7, ⇧⌘9 | Bulleted list, numbered list, quote |
| ⇧⌘L, ⇧⌘U | Task, tick the task |
| Click on a task's box | Tick it, or untick it |
| ⌥⌘C | Code block |
| ⌥⌘M | Add a note for an agent after the selection, or above a code block or table (Notes menu) |
| ⌥⌘N, ⇧⌥⌘N | Next note, previous note |
| ⌘/ | The list of every shortcut |

⌘← and ⌘→ switch tabs, so they no longer jump to the start and end of the line.

The Format menu holds the commands on the text, and each one undoes itself: on bold text ⌘B takes the bold off, on a heading 2 ⌥⌘2 makes it plain again. They work on the selection, line by line, and leave blank lines alone. The shortcuts on digits go by the key's place, like ⌘1, so they are the same on a French keyboard. Each is one ⌘Z, and the file changes only when you save.

## How it behaves

- The first time Plain starts with no file, it shows a Welcome tab in place of the empty one: what Plain does, in Markdown that shows it, the keys that differ from other Mac apps, how to make Plain the default app, and how to report a problem, on GitHub or through an agent. It is not a file: an untitled tab, which ⌘W closes without a question until it is edited. Help > Welcome to Plain shows it again. Its text is `Resources/Welcome.md`.
- Tabs sit in the title bar, right of the window's buttons. Each tab is one line: its file's name, and at its right end the writer's logo and "+4 −2" when an agent changed the file since you last saw it, "Not merged", and the number of conflicts on amber. The name never moves when the counts come or go. The tab in front is filled (white in light, a lighter grey in dark), its name bright; the others have no fill, a grey name and faded counts. Under the pointer a tab gets a faint fill and a ×, in the place of its counts; the tab in front keeps its counts and shows its × right of them. "+" after the last tab opens a new one. Click a tab to bring it to the front; its counts then open its review panel, as the title's do with one tab. Drag a tab along the row to move it; pull it down out of the row and it becomes a window of its own, which follows the pointer; drop it, or the title of a window with one tab, on another window's row and it joins it there. Too many tabs for the width: they shrink to about 100 pt, then the row scrolls sideways with the trackpad or the wheel, "+" staying at its end and the tab in front kept in view. After closing a tab with its ×, the others keep their widths while the pointer stays in the row, so the next × is under it; they take their own widths once the pointer leaves. Switching, opening and closing tabs is instant: no window zoom or fade. With one tab the title bar shows the title on the line of the window's buttons: the name, then the logo and the counts, the conflicts or "Changed on disk, not merged".
- The text in the window is always the raw Markdown of the file. Markers are hidden by not drawing them. Nothing is added, removed or replaced.
- The text sits in a column about 80 characters of its font wide, centred with even margins when the window is wider. A narrower window uses its whole width. Code blocks and the bars of what changed follow the column. A table starts at the column's left edge too, but may take the room up to the window's right margin, so a wide table keeps readable columns.
- List markers `-` `*` `+` are drawn as bullets, • ◦ ▪ by level. An item right under another item of its list has a little room above it (4 pt at 13), so the items read apart; the wrapped lines of one item stay tight. A task's box is drawn as a checkbox, ticked for `[x]`, and a done task's text is grey. A click on a box ticks the task, or unticks it, as ⇧⌘U does for the caret's: that task only, one ⌘Z, and the caret, the selection and the page stay where they were. It works in a terminal's pane too. With a key held, or with the caret between the `[` and the `]`, a click there is a click in the text.
- To make a table, type `/table` alone on a line and press Return, or choose Table > Insert Table (⌥⌘T). You get an empty table of three columns with the caret in its first cell. In a table, Tab goes to the next cell and ⇧Tab to the one before; Tab in the last cell adds a row. The Table menu adds and deletes rows and columns where the caret is, and a right click in a table shows the same commands, after putting the caret where you clicked. There is no row above the header, and the header, the `---` row and the last column cannot be deleted: those items are off. Each of these is one ⌘Z, and the file changes only when you save. Elsewhere Tab types a tab, and in code `/table` is just text.
- A table is drawn as a grid: lines in place of its pipes, the header row bold on a faint band, the `---` row as a thin line, rows a little taller than a line of text. When its last column does not fit in the window, that column's cells wrap inside it. When another column does not fit, the short columns keep their width and the long ones share the rest of the room: each cell wraps inside its column and each row is as tall as its tallest cell, as in a browser. Resizing the window shares the room again. The Markdown does not change.
- A quote has a thin bar down its side instead of `>`, one bar for the whole quote with round ends, and its text in the colour of the text. A code block sits on a band with round corners. Its fence lines (```` ```swift ````, ```` ``` ````) are whole lines on the band with their text not drawn: the opening one shows only its language, dimmed, at the right, beside the copy button. The code starts 12 pt in from the left of its band. Inline code has a rounded background. Headings have room above them, more for a higher level, and levels 1 to 3 are larger. A rule (`---`, `***`) and the `===` or `---` row under a heading are drawn as a thin line across the column, their characters hidden like markers.
- A code block has a copy button at its top right, on its fence line. A click puts its code on the clipboard: without the fence lines, and without the `>` or the indent of a quote or list item around it. The icon is a tick for a moment. The text, the caret and the file do not change. An empty code block has no button.
- The line that holds the caret shows its own markers, dimmed: a heading's `#`, in the margin left of the title so the title does not move (as typed, before it, when the window has no margin), a fence line as typed, and its bullets and `>` as typed. A task's box stays drawn; with the caret between its `[` and `]` it shows them as typed, dimmed, in the box's place, so the line does not move. Of its bold, italic, struck text, code, links and notes, only the one the caret is in or right next to shows its markers, and only once the caret has rested on it for about half a second: arrowing or clicking through a line moves nothing. They then slide open in about 160 ms (at once with Reduce Motion), and hide at once when the caret leaves. Right after you type, the line shows as typed at once. A link's address shows as `(…)` until the caret goes inside its parentheses. A selection inside one line shows the markers of what it touches; one that spans several lines shows none. A table row shows all its markers and pipes at once. Nothing is shown until your first click or key press in a file.
- To rename a file, double-click the name on the tab in front (or the title when there is one tab), or choose File > Rename… (⌃⌘R). A field opens under it with the name, the part before the extension selected. Type the new name and press Return: the file is renamed on disk, in its folder, and its bytes do not change. Escape, or a click elsewhere, changes nothing. The tab, its title and its path become the new ones, unsaved edits stay unsaved, and the marks of what changed and `Plain --changes` follow the file to its new name. A name typed without an extension keeps the file's one (`.md` stays `.md`); one typed with `.md`, `.markdown`, `.yml`, `.yaml` or `.txt` is taken as typed, so `.md` to `.yml` shows the file as YAML. A name that already exists in the folder is refused with a message under the field, and nothing changes. An untitled tab asks where to save, as Save As does.
- Plain saves when you leave the file: you go to another tab or app, close the tab, or quit. It asks nothing, and never writes while you type. ⌘S still saves at once. A note you are typing is kept and saved too.
- Some edits wait for you instead, and closing the tab or quitting asks about them: a conflict still open, a file that was deleted, a tab with no file yet, and a file Plain cannot write. So does a tab `Plain --wait` waits on.
- If the file changed on disk since Plain last read it and Plain could not merge that version (it adds or removes the byte order mark, is not UTF-8, or was written a moment before the save), a save asks which version to keep. Cancel is the default answer.
- A file rewritten on disk while you have no unsaved edits reloads by itself and keeps the same line at the top.
- With unsaved edits, Plain merges the two, line by line and then word by word on lines you both changed, from the version it last read, as `diff3` does. When the agent changed other words than yours, even on the same line, its changes go into your text: your edits stay, still unsaved, the caret and the line at the top stay where they were, the agent's part shows as what changed (green, red marks, bars) and yours does not, and the next ⌘S asks nothing. ⌘Z (Undo Changes from Disk) takes the agent's part out. When the agent changed a word you changed, or one right next to it with nothing unchanged between (not even a space), those lines are a conflict: everything else is merged as above, and your lines stay, with a thin amber bar left of them and the words that differ from the agent's underlined in amber. Under them a box says "You and Claude both changed this line" (Codex, or "the disk" for a writer Plain does not know) and shows both versions, yours and the agent's, one row each: the words both have are dimmed, the words that differ are filled, amber on yours, blue on the agent's, and a line only one side has is filled whole. "Keep yours" closes the box and leaves your lines; "Take Claude's" puts the agent's lines in place of yours, one undo step, shown as the agent's change. Click the box, or go to it with the conflict count, and ↩ keeps yours, ⌥↩ takes the agent's; typing, a paste, a click in the text or Esc give the keys back to the text, so Return always types a newline while you write. ⌘Z after either brings the box back. The title says "2 conflicts" in amber after the file's name: a click goes to the next one, and Edit > Next Conflict and Previous Conflict go either way. Once every conflict is decided, ⌘S asks nothing. ⌘S with one still open asks once: keep your lines there and save, or cancel. Another write of the agent while conflicts are open is merged again from its new version: an open conflict comes back with what you typed in it, a decided one is not asked again unless the agent changes those lines again. The file changes only when you save.
- ⌘-click opens a web link in the browser and a link to another `.md` file in a new tab. Another kind of file opens with its default app. A program or a script is shown in Finder, never run.
- A link to a Markdown or YAML file with a line, as agents write them (`plan.md:42`, `plan.md:42:7`, `plan.md#L42`), opens the file, or selects its tab, with that line at the top of the window and the caret at its start. The column is not used. A line past the end goes to the last line. A link with a line to another kind of file opens the file as without one.
- Go to a section: ⇧⌘O (Edit > Go to Section…), or Go to Section… in ⌘K, opens the ⌘K panel on the file's headings, "Go to Section" written at the start of its field: the same headings that are drawn bold, so none from front matter or code, each with the section it is in at the right. The one the caret is in is selected. Typing filters the list, and the rest of the first name that starts with what you typed shows in grey: ⇥ takes it. Typing `go to ` and a name in ⌘K goes there too. ↑ and ↓ move, Return or a click puts that heading at the top of the window, in 80 ms, with the caret on it. ⌫ in an empty field goes back to the commands, Escape closes it. It is off in YAML, and beeps in a file with no heading.
- A table of contents: type `/toc` at the start of a line (or choose Table of Contents in ⌘K or the Format menu) and Return writes, in place of the line, `<!-- toc h2-h3 -->` and under it a list of links to the headings, `- [Title](#title)`, nested by level. Give the levels after it: `/toc h1` (H1 only), `/toc h1,h2`, `/toc h1-h4`; the row shows them at the right. Without any, it lists the two levels under the title (H2 and H3 under a single H1 at the top; H1 and H2 when there are several). The anchors are GitHub's, so the links work there too, and ⌘-click on one (or ⌘Return) goes to its heading. One ⌘Z. The `<!-- toc … -->` line is not drawn and takes no room, unless the caret is on it: ↑ or ↓ from the line next to it gets there. It says the list is Plain's to keep: after you add, rename or delete a heading, once the caret has left it, the list is written again to match, as its own undo step (Edit > Undo Update Table of Contents). Plain does this only after your own edits: never on its own after an agent's write, an undo or a redo; a list an agent left stale catches up at your next edit in the file. The file changes only when you save.
- The contents card: View > Show Contents (⌃⌘S, or Show Contents in ⌘K) shows a small card at the top right of the text with the file's headings, three levels, the title left out, in the font of the text. The section at the top of the window is marked as you scroll, and a click goes to its heading in 80 ms. It floats over the text, so in a narrow window it can cover some. Off at first; it is for every tab and remembered across launches. ⌃⌘S again hides it.
- Insert a block: type `/` at the start of a line, after its indent, `>` or list marker, and a small list opens under it, each block with its Markdown sign in a column: Text, Heading 1 to 3, Bulleted List, Numbered List, Task, Quote, Code Block, Table, Picture, Movie, Drawing, Divider, Table of Contents. Typing after the `/` filters it, by the words of the name or a short form (`h2`, `#`, `todo`, `ul`, `ol`, `code`, `image`, `video`, `excalidraw`, `hr`, `---`). Picture, Movie and Drawing open the file chooser and put the file on that line (see [Pictures and Excalidraw diagrams](#pictures-and-excalidraw-diagrams)). ↑ and ↓ move, Return or a click takes the `/` and what you typed away and makes the block, one ⌘Z for both. A heading, list, task, quote or Text changes the line. A code block, a table or a divider (`***`) takes the line's place when nothing else is on it, and goes under it when there is. Escape, or a space after a word that finds nothing, closes the list and leaves what you typed. `/table` then Return makes the same table as before. Nothing opens in code, front matter or YAML.
- ⌘K (Format > Command…) opens a panel at the caret with a search field. Agent comes first, one row: Send My Edits to Claude, or to Codex, after the agent that last wrote the file (Send My Edits to Agent… when Plain does not know), the same as ⇧⌘D. Then every Format command under Text and Blocks (Table of Contents last, with its levels) and every Table command under Table, then Go to Section…, Next Change and Previous Change under Navigate and Show Contents and Settings… under View, each with its keys, one small rounded cap per key; those that do nothing there are left out. Bold is selected when it opens, so Return alone never sends anything. Type to filter, ↑ ↓, then Return or a click runs it on the selection, or on the caret's line, exactly as its menu item does. Escape, ⌘K again or a click elsewhere closes it and leaves the text and the selection as they were. Make a link is on ⇧⌘K.
- Mention another file: type `@` at the start of a word and a list of the Markdown files near this one opens under it: those in its folder and below, or, in a git repository, the whole repository from its root. Files open in other tabs come first, then the most recently changed. Typing after the `@` narrows the list loosely, word by word, on the file's name and folder (`pl no` finds `plans/notes.md`). ↑ and ↓ move in it, Return or a click writes a normal Markdown link in place of the `@` and what you typed, `[The file's first heading](../path/to/file.md)` (its name when it has no heading; a space in the path is `%20`), which ⌘-click opens and agents read. That is one ⌘Z. Escape closes the list and leaves what you typed as text. `name@mail.com`, an `@` in code or front matter, and YAML files open nothing. Hidden folders, `node_modules`, `build`, `dist` and other build folders are skipped, and a scan stops after 50,000 names or 5,000 Markdown files. The scan runs in the background and its results are reused for 15 seconds. Files open in other tabs show at once. A file never saved has no folder to link from: the list says to save it first.
- Notes for an agent. Select a passage and press ⌥⌘M (Notes > Add Note…): a small field opens there. Press Return or click elsewhere to keep what you typed. The document gets `<!-- note: "the words": your text -->` right after the selection, or `<!-- note: your text -->` at the caret, as one ⌘Z. The words you selected are named in the note, so the agent knows what it is about, and Plain draws them on a soft amber tint; a long selection is named by its first and last words. When those words are changed later, the tint goes, and the note says which words it was about. Click an existing note to edit it, then press Return or click elsewhere to keep the edit. Escape changes nothing. The file on disk changes only when you save. An agent finds notes with `cat` or `grep note:`, and they survive git, so you can leave notes where changes should go and tell the agent "apply my notes". A selection that ends with a line break gets its note at the end of its last line. At the very start of a line's text the note goes at the end of that line, since a comment there would turn the whole line into raw HTML. A note in that exact form, yours or an agent's, is drawn as a small amber speech bubble in its place; the pointer over it, or a click on it, shows its text. It stays a bubble with the caret next to it too: the caret steps over it, and ⌫ right after it takes the note out. ⌥⌘N and ⇧⌥⌘N go to the next and previous note, round from the last to the first. Notes > Delete Note takes out the note at the caret, and its line when nothing else is on it. The field opens at the selection and the window stays where it is. In a table, the note goes in the cell, where you made it; a `|` you type in it is written `\|` in the file and shown as `|`. The `---` row or the whole table selected gives a note on its own line above the table. In a fenced code block, ⌥⌘M puts the note on its own line just above the block, the code untouched: selected lines of code are named, `<!-- note: lines 2-3: … -->` (counted from the first line after the fence), and a caret gives a note on the whole block. A selection of whole blocks over several lines gets its note above the first one too. Such a note, alone on its line right above a code block or a table, takes no room, as the table of contents marker; its bubble is in the right margin beside the first line it names, and those lines get a thin amber underline (for the whole block, only while the pointer is on the bubble or its card is open, which says "Lines 2–3" when it names lines). ↑ and ↓ stop on its line, and Delete Note takes the whole line out. A note holds one line, without `--`. In indented code, front matter or YAML a note is text, and Add Note beeps there.
- Edit > Copy Without Notes copies your selection or, with nothing selected, the whole file. It keeps examples in code and front matter. Regular Copy still includes the notes
- Plain shows what changed in a file since you last saw it, as an agent's edit lands, quietly: new words get a thin green underline, each changed line a thin bar in the margin, and lines removed whole a short red dash in the margin where they were (the pointer over it shows the lines, a click puts them back, one ⌘Z). That is all you see when the file opens. To go through the changes one at a time in the text, ⌥⌘G (or ⌥⇧⌘G from the end) or a click on a change's bar opens a review bar right under that change's line, the text below moving down to make room. The change is then in focus: its new words on a soft green fill, the words they replaced just before them, struck through in red. Those old words are drawn, never in the file. In a table they show in the bar instead, so the row keeps its columns. The bar says who changed it ("Claude", "Codex", or "Changed on disk" when Plain does not know) and which one of how many, and offers Keep (Return), Put back (Delete), or Remove when the change only added text, ↑ ↓ and ×. Keep makes that one change seen and moves to the next (⌘Z brings it back); Put back gives the text what was there, one ⌘Z, and moves on; after the last change the bar closes. Its keys work whenever it shows. Typing, a click in the text, a selection change or Esc closes it, and that key or click goes to the text, so ↩ and ⌫ never eat your typing. After the file's name the title shows the writer's logo and "+4 −2", the lines added and removed as git counts them. A click there, Edit > Review Edits (⌥⌘R) or "Review Edits" in the ⌘K palette opens the review panel on the right, beside the text, which re-centres in the room left: the changes as a unified diff, each run of changed lines one block under its heading, the old lines with "−" on red, the new ones with "+" on green, the changed words darker. The selected block is the change in focus in the text; ↑ ↓ move between blocks and scroll the text to them, Return or Keep keeps the block, Delete or Put Back puts it back (one ⌘Z each), Esc or ✕ closes the panel, and the same again closes it. It stays open while an agent writes again, showing the new changes, and closes by itself once nothing is left. Keep All (⌥⌘Y, the panel's top row, Edit > Keep All Changes) clears every mark. Plain marks indentation changes on nonblank YAML lines. It ignores other changes made only of spaces or tabs. Closing the tab and quitting count as seen too: what is on disk at that moment. A note is never part of a change, yours or an agent's: an agent's new note shows as its bubble with no mark, and adding a note on a changed word leaves the marks as they were.
- What you last saw is the text of the file when you closed its tab, quit, or chose Keep All, and each change you kept, kept for each Markdown or YAML file under 1 MB. The marks show a moment after the text. A file Plain never showed you opens with no marks, and is remembered from then on. A file rewritten while it is open reloads and keeps the marks since what you last saw, with the new changes added. What you type yourself is never marked: an edit outside every change leaves the marks as they were, and one inside a change stays part of it.
- An agent asks what you changed with `Plain --changes file.md` (`/Applications/Plain.app/Contents/MacOS/Plain --changes file.md`). It prints, as a unified diff, what you saved in Plain since the last version of the file written by someone else. A save from Plain is yours; any other write to the file is someone else's. It says "Nothing" when there is nothing, and that Plain has no record of a file it never showed. It covers saved text only, and says so when a tab of the file holds edits not saved yet. It works whether Plain runs or not, and it never writes to the file.
- Send to Agent (⇧⌘D, or Send My Edits in ⌘K) saves the tab, then hands what you changed and your notes to the agent session the file belongs to: the one that wrote the version you started from, else the last one that wrote it or that a send of it went to, else the last one whose reply linked to it. Plain writes a handoff file (the diff `Plain --changes` prints, and each open note with its line and the lines around it) in `~/Library/Application Support/com.clementrog.plain/Handoff/Sent/`, and gives the session one line pointing at it: "I edited <file> in Plain. My changes and open notes are in <handoff file>. Keep my edits, apply my notes, then delete each note you did." A Codex conversation that is open gets it through `codex queue`. A Claude session gets it typed into its Rex pane, when Rex shows that Claude there; a prompt you left half typed in that pane goes with it. Plain finds a Claude conversation by its id, in whatever pane and account it is open now. When Claude is waiting on a question, Plain sends nothing and says so. A conversation that is closed reopens in a new Rex tab, with the line as its next message. When Plain knows no session, or the one it knows cannot take the line, a sheet offers to resume that conversation or start a new Claude or Codex, in the folder you pick, in a new Rex tab; the next send of that file goes to the Claude you started. The [agent hooks](#send-to-agent-the-hook) tell Plain which session wrote the file. See [Send to another Mac](#send-to-another-mac) for Rex copies.
- Plain stores each document's local history in `~/Library/Application Support/com.clementrog.plain/Seen/`: one JSON file per document, named by a hash of its real path, holding the text you last saw, the text you last saved, and the last version someone else wrote. Only you can open that folder. It keeps the last 500 files, and drops the one written longest ago. Plain Dev keeps its own, under `com.clementrog.plain.dev`. A file Plain follows when it moves keeps what Plain remembers of it.
- Raw HTML other than notes, math between `$…$` or `$$…$$`, and the definitions of footnotes (`[^1]: …`) are shown as typed.
- Only UTF-8 files open. Anything else is refused with a message and left untouched.
- A YAML file (`.yml`, `.yaml`), or any file whose name does not end in `.md` or `.markdown` (git's `COMMIT_EDITMSG`, a `.txt`), is shown as typed, in the mono font whatever the font of the text: nothing in it is read as Markdown, so a `#` comment stays a comment. A line that wraps goes on under its indent, after the `- ` of a list item. Tab types two spaces, since YAML does not allow a tab as indent. The Format and Table commands are off, and `/table` is just text. Saving, reloading and the question before replacing a version on disk work as for Markdown. ⌘-click on a link to a `.yml` or `.yaml` file opens it in a new tab.

## Pictures and Excalidraw diagrams

Put the files next to your Markdown and give each picture or drawing its own line.

```markdown
![The login form](shot.png "Login screen")

![The steps in order](flow.excalidraw "From first draft to review")
```

- The words in quotes make a small caption under the picture or drawing. A long one wraps. Click it to edit it in the Markdown. Leave the quotes out for a picture on its own. The alt text in brackets stays in the Markdown.
- Put the caret on the line, or click the picture or drawing, to see its Markdown in grey above it. The text below stays where it is.
- Point at a picture or drawing for its "Open in …" button, or press ⌘Return with the caret on its line.
- A local video (`.mov`, `.mp4`, `.m4v`) works the same way: `![The import](import.mov "Importing 12 clients")` shows its first frame, its length and a Play button. Play runs it in place with the Mac's own player. It pauses when you scroll it away, switch tabs or start another clip. Videos have no size limit.
- Pictures keep their colours in light and dark. A pixel is one point, or half a point for a name like `shot@2x.png`. Drawings start at three quarters of their Excalidraw size at 13 pt text, use Excalidraw's light and dark colours and leave out a white background. Both shrink to fit the window and can extend past the text column.
- Plain reads PNG, JPEG, GIF, WebP, HEIC, TIFF, BMP, SVG and PDF, along with other image formats macOS draws. Only the first frame or PDF page shows. The limits are 20 MB and 64 million pixels. If a file is missing, unreadable or too large, a block in its place gives the file's name and the reason. Click the block to fix the path. A missing file shows as soon as it is written.
- When the file changes on disk, Plain draws it again and keeps the text you were reading in place. Double-click or ⌘-click opens the file in its default app. If no app opens an Excalidraw file, Plain shows it in Finder.
- The path can be relative to the Markdown folder, absolute, or start with `~/`. Use `%20` for a space. Web images stay in the text. Images in a sentence, list, quote, table or code stay in the text too.
- To add one without typing it: `/picture`, `/movie` or `/drawing` at the start of a line (or Format > Insert Picture, Movie or Drawing…) opens the file chooser; drag pictures, videos or `.excalidraw` files from Finder onto the text; or press ⌘V with a screenshot on the clipboard. Each file goes on its own line, `![name](path)`, with a blank line around it only where a list, quote or table would take it in. A file from outside the note's folder is copied next to the note first, under its own name (`name-2.png` if another file has that name); a pasted screenshot is saved as `<note>-1.png`. Nothing is ever written over a file, and ⌘Z takes the line out but leaves the file. A note never saved asks where to save first. A paste that holds text as well as a picture pastes the text.

For agents:

| Command | What it does |
|---|---|
| `Plain --diagram` | Prints how to write a diagram: the link, the format, the rules |
| `Plain --diagram flow.excalidraw [out.png] [--dark]` | Prints what is drawn and one `CHECK` line for each problem (text too long for its shape, an element not drawn), and draws it to a PNG. It never writes the `.excalidraw` file |

To teach your agent, install the [Plain skill](../skills/plain/SKILL.md) (see the README). Or add to its instructions: "To draw a diagram in a Markdown file, run `/Applications/Plain.app/Contents/MacOS/Plain --diagram` first."

Hand-drawn text uses Excalidraw's font, Excalifont, when it is installed on the Mac, and Chalkboard otherwise. A picture in a drawing must be a bitmap (PNG, JPEG, GIF, WebP): an SVG in it is not drawn. A pen line has one width.

## Embed Plain in your app

Plain's editor is a Swift package view, `PlainEditorView` in the library `PlainKit`. A native Mac app (AppKit, or SwiftUI through `NSViewRepresentable`) on macOS 26 adds this repo as a package and drops the view in. Electron and web apps cannot link it.

```swift
.package(path: "../plain"),   // in Package.swift
.product(name: "PlainKit", package: "plain"),
```

```swift
import AppKit
import PlainKit

let editor = PlainEditorView()
editor.text = "# Hello\n\n- [ ] a task\n"
editor.onTextChange = { [weak editor] in
    guard let editor else { return }
    save(editor.text)
}
editor.onLinkClick = { destination in
    guard let url = URL(string: destination),
          let scheme = url.scheme?.lowercased(),
          scheme == "https" || scheme == "http",
          let host = url.host, !host.isEmpty else { return }
    NSWorkspace.shared.open(url)
}
window.contentView = editor
```

This example opens absolute HTTP and HTTPS links in the default browser. It ignores local and relative links.

The view shows and edits Markdown as Plain does, and `text` is always exactly what was typed. `editor.showHeadings()` shows the list of sections that ⇧⌘O shows in Plain, `PlainEditorView.showsContents` turns the contents card on for every view (`PlainEditorView.onContentsShownChange` tells the host, to remember it), and `editor.showCommands()` the commands that ⌘K shows; `editor.agentCommand` gives the palette an Agent row first (an `AgentCommand`: who wrote the file, the keys, what it runs), asked each time the palette opens, and `editor.hostCommands` more rows of the host's own after it, or last, under View, with `underView: true` (`HostCommand`s); bind them to a menu item or a key. `/` at the start of a line works as in Plain. The rest of what a host can set: `isEditable`, `mode` (`.markdown` or `.yaml`), `PlainEditorView.font` (`.systemMono`, `.systemSans`, `.systemSerif`, `.systemRounded` or `.family("Georgia")`) and `PlainEditorView.fontSize` (13 by default), each for every view of the app at once. Add `PlainEditorView.formatMenu()`, `PlainEditorView.tableMenu()` and `PlainEditorView.notesMenu()` to the menu bar and ⌘B, ⌥⌘T, ⌥⌘M and the rest work. Files are the host's: PlainKit writes none. Set `editor.documentURL` to the file the view shows and typing `@` lists the Markdown files near it, as in Plain, and writes a link relative to its folder; that list reads names and dates of the files around it, and the first heading of the file picked. Without it, `@` says there is nothing to mention yet. Set `editor.onDiagram` to supply the bytes of a local image or Excalidraw file named in the text. Return nil for a missing file and call `editor.diagramsChanged()` when a file changes. To say why a file has no preview, set `editor.onEmbed` instead and return an `EmbedFile`: `.data`, `.missing`, `.denied`, `.unreadable` or `.tooLarge(bytes:)`. For a video (`.mov`, `.mp4`, `.m4v`) return `.movie(url)`, the file itself: PlainKit makes its poster and plays it from there, and never reads it whole. Set `editor.onEmbedOpenTitle` to name what opening a file does, such as "Open in Preview". The click reaches `onLinkClick`. Set `editor.onAddMedia` to let the user add pictures, movies and drawings: it gets a `MediaRequest` (`.choose(kind)` from the `/` menu or Format > Insert Picture, Movie or Drawing…, `.files(urls)` from a drop or a paste of files, `.picture(png)` from a paste of a picture with no text) and a `MediaPlace`. Put the files where you want, then call `place.fill([(alt: "shot", path: "shots/shot.png")])` with each path from the note's folder, and PlainKit writes the lines there as one undo step, or `place.drop()`. Without it, the `/` rows and the menu item are off and drops and pastes do what they did. Each view keeps its own undo steps: Edit > Undo undoes the typing of the view with the keyboard, and setting `text` forgets that view's steps only.

To show what changed since an older version, give the view that text: `editor.baseline = old`. Over its own text it then marks the changes. `nextChange(_:)` and `previousChange(_:)` open a review bar under one change, in room the layout leaves under its line, with Keep and Put back: that change is in focus, its new words on a soft green fill, the words they replaced struck through before them, or in the bar for a table (drawn in room the layout leaves, never in `text`). Typing, a click in the text or Esc closes the bar. The other changes get a thin underline, every changed run of lines a bar in the margin, lines only removed a red dash there (the pointer over it shows the lines, a click puts them back as one undoable edit). In YAML mode the view marks indentation changes on nonblank lines. It ignores other changes made only of spaces or tabs. Typing in the view outside every change is not marked: the view applies it to the baseline too, so `baseline` then holds it. Typing inside a change stays part of it. Notes (`<!-- note: … -->`) are left out of the comparison on both sides: no note is ever tinted or counted, and `baseline` holds the current notes between the changes. `changeCount` and `onChangesChange` tell how many changes it shows, `changedLines` the lines added and removed, `nextChange(_:)` and `previousChange(_:)` open the bar or move it from one change to the next (add them to a menu), `changesWriter` names who made them on the bar, `onKeep` gives the baseline after a Keep, and `baseline = nil` clears the marks. The marks never change `text`.

Notes for an agent, `<!-- note: … -->`, are drawn as a small mark that shows the note's text under the pointer, as in Plain. The Notes menu's items go to the view with the keyboard as the responder actions `addNote:`, `nextNote:`, `previousNote:` and `deleteNote:`; from code, `addNote()`, `nextNote()`, `previousNote()` and `deleteNote()` do the same, and `notes` lists the text of each note in order, with the words it names, `"the words": text`. A note is an ordinary edit of `text`.

`swift run PlainKitDemo` opens a small app built this way. `swift run PlainKitDemo --check out.png` checks it with no window on screen and draws it to a PNG.

## Checks

`./check.sh` builds and checks `dev/Plain.app`. It uses the committed samples and a large generated Markdown file. Full output goes into `logs/`. To use your own input, set `PLAIN_REAL_FILES` to space-separated folders. The script reads Markdown files modified in the last 30 days from those folders. You can set it in the environment or in a gitignored `local.env` at the repo root. Assignments in `local.env` take precedence.

The self-test drives the app with keys and clicks. The speed run also needs Plain in front. By default both use an optional macOS virtual machine, if available. To set it up, install [Tart](https://tart.run) and `sshpass` with `brew install cirruslabs/cli/tart sshpass`, then run `tart pull ghcr.io/cirruslabs/macos-tahoe-base:latest`. Each run uses a fresh copy of the image. Compare speed numbers from several runs in the same environment.

`./check.sh --no-wait` skips both window checks, even when a virtual machine is available. Without a virtual machine, a run also skips both unless you pass `--here`. With `--here`, the window checks use your screen. The self-test waits for an unlocked screen and three minutes of idle time. Add `--no-wait` to skip that wait.

An incomplete run exits 3 if everything it ran passed. A failure exits 1. A complete pass exits 0.

The app carries the checks itself:

| Command | What it does |
|---|---|
| `Plain --render in.md out.png [--caret N] [--dark] [--sans \| --font name] [--size N] [--in-pane] [--top-line N] [--baseline old.md [--hover N]] [--note N] [--theme file.plaintheme]` | Draws a file to a PNG with no window. With a baseline, with the marks of what changed since; `--hover N` shows what the Nth red dash (lines removed) holds; `--note N` shows the text of the Nth note mark; `--in-pane` draws code blocks and tables as `--pane` does; `--theme` takes the colors of a theme file; `--font` takes `serif`, `rounded` or the name of a font family |
| `Plain --render-shortcuts out.png [--dark]` | Renders the shortcuts list to a PNG with no window. Use `--dark` for dark mode |
| `Plain --dump in.md [--caret N] [--sans \| --font name] [--size N] [--baseline old.md]` | Prints, line by line, the text left visible and the style of each run, then each note. With a baseline, then each change |
| `Plain --roundtrip list.txt` | Loads every listed file as a document does and compares the bytes a save would write |
| `Plain --check-files` | Checks saves, reloads, file moves, YAML handling and terminal wait notices in a temporary folder |
| `Plain --check-styles` | Asserts on the dump for every Markdown element |
| `Plain --check-changes` | Checks the diff behind the marks of what changed, and that the marks never change the text, with the speed on a 650 KB file |
| `Plain --check-seen` | Checks what Plain remembers of each file, the marks since a file was last seen, and `Plain --changes`, in a temp folder with a store of its own |
| `Plain --check-merge` | Checks how disk writes merge with unsaved edits, including conflicts, undo and change marks |
| `Plain --check-handoff` | Checks Send to Agent: the writer hook on real Claude and Codex payloads, the writer choice, the handoff file, and delivery with Rex and Codex answered by the check |
| `Plain --check-phone` | Checks turning [your files on your iPhone](#your-files-on-your-iphone) on and off, in made-up homes, with launchctl, Tailscale and the bridge answered by the check |
| `Plain --check-themes` | Checks the [theme](#colors) files: each reads, its words have the contrast they need, a broken file says what is wrong, Plain's own colors are those of before, and yours are written, read, named, linked and replaced as they should be, in a temp folder |
| `Plain --notes file.md` | Lists saved notes by line number, skipping code, front matter and YAML files |
| `Plain --changes file.md` | For agents, not a check: what was saved in Plain since the last version someone else wrote, as a unified diff |
| `Plain --record-write [claude\|codex]` | Reads the agent's write hook JSON from stdin and records its Markdown and YAML writes |
| `Plain --record-stop [claude\|codex]` | Reads the agent's Stop hook JSON from stdin and records the end of its turn |
| `Plain --close-port` | For Plain's own agent, not a check: takes Plain's line out of Tailscale Serve after [your files on your iPhone](#your-files-on-your-iphone) were turned off while Tailscale was off |
| `Plain --wait-turn <handoff> [<file>]` | Waits up to 30 minutes for the turn that took the handoff to end or for a later recorded write to the optional file. Prints JSON when either happens |
| `Plain --owner file.md <fingerprint>` | For the other Mac's Plain, over ssh: whether a session here made that text of the file; prints JSON |
| `Plain --deliver file.md` | For the other Mac's Plain, over ssh: the handoff text on stdin, delivered to the session the file belongs to here; prints the outcome as JSON |
| `Plain --open-session <resume\|claude\|codex> <folder> <file> <line>` | For the other Mac's Plain, over ssh: the sheet's choice, run here; prints JSON |
| `Plain --wait file [file …]` | Not a check: opens the files in Plain and returns once their tabs are closed, for `$EDITOR` |
| `Plain --open file [file …]` | Not a check: opens the files in Plain, then brings Plain forward once, on the last file's tab. For agents showing you docs on this Mac. Exit 1 when a file does not exist (nothing is made) or Plain cannot open it |
| `Plain --pane file.md` | Not a check: the file in Plain's own editor, inside a terminal that shows pictures: Rex, Ghostty, cmux, iTerm2, WezTerm, or the one in VS Code 1.110 or newer once `terminal.integrated.enableImages` is on, which `Plain --add-to-vscode` sees to. In another, it says so in one line and exits 1. No window, no Dock icon. ctrl+s saves, ctrl+q closes (ctrl+w in VS Code, which keeps ctrl+q for itself), ctrl+z undoes, ctrl+n leaves a note, ctrl+t inserts a table, ctrl+g sends your edits and notes to the Claude or Codex in the same Rex tab, else to the session that wrote the file. A click on Note or Send in the last row does the same, `/` lists the blocks as in the app, and the ⌘ shortcuts work when the terminal passes them. Questions are asked in the last row, and it says what was sent, or why nothing was. A pane closed with unsaved edits leaves the file alone and keeps them in a copy; the next pane on that file says where. Checked by `scripts/pane-check` |
| `Plain --add-to-rex` | Not a check: adds Plain to Rex, as Plain > Add Plain to Rex does. It copies a small plugin to `plugins/plain/init.lua` beside your Rex settings (`~/.config/rex/init.lua`) and adds two lines at the end of those: a comment and the line that loads the plugin. Rex checks the result first, and when it finds an error nothing is changed. A copy of your settings from before is kept in `~/Library/Application Support/com.clementrog.plain/Rex/`. If you already use ⇧⌘M in Rex, it stays yours: end Plain's line with `.setup{ key = "alt+cmd+m" } end)` to choose another. After an update of Plain, run it again to update the plugin. Checked by `scripts/rex-check` |
| `Plain --remove-from-rex` | Not a check: takes out those two lines and the plugin, and nothing else |
| `Plain --add-to-vscode`, `Plain --add-to-cursor` | Not a check: adds Plain to VS Code or Cursor, as Settings > Apps does. See [In VS Code, Cursor and other terminals](#in-vs-code-cursor-and-other-terminals). After an update of Plain, run it again to update the extension. Exit 1 when nothing could be done, with the reason. Checked by `scripts/apps-check` |
| `Plain --remove-from-vscode`, `Plain --remove-from-cursor` | Not a check: takes the extension out, and nothing else |
| `Plain --add-command` | Not a check: puts the `plain` command in the first of `~/.local/bin`, `~/bin`, `/opt/homebrew/bin` and `/usr/local/bin` that is in your PATH and yours to write in. If you already have another `plain`, or there is no such folder, it says so and changes nothing. It never edits your shell's files |
| `Plain --remove-command` | Not a check: takes that file out, and nothing else |
| `Plain --here [file …]` | What the `plain` command runs: one file opens in the terminal when it shows pictures. Otherwise, and for several files, it opens in Plain's window. Without a file, Plain comes forward |
| `Plain --list-files <folder …>` | For the extension: prints the Markdown files of the folders as JSON, newest first, without what git ignores |
| `Plain --agents` | Not a check: lists the Claude Code and Codex accounts of this Mac, one per line, each with its state. See [the hook](#send-to-agent-the-hook) |
| `Plain --add-to-agent <folder>` | Not a check: sets Plain up in that account, such as `~/.claude`, as Settings > Agents does. Exit 1 when nothing could be done, with the reason |
| `Plain --remove-from-agent <folder>` | Not a check: takes Plain's two entries out of that account, and nothing else |
| `Plain --rex-files <pane>` | For the plugin: prints the Markdown files its list shows for a Rex pane, as JSON. First those the agent in the pane wrote, when the [agent hooks](#send-to-agent-the-hook) told Plain, then those of the pane's folder or git repository, newest first, without what git ignores |
| `Plain --bench large.md medium.md` | Prints the speed numbers next to their targets. Each file is opened 15 times. The last line says how long the run took, and how much of it the opens |
| `Plain --feedback` | Prints the build and system details with instructions for reporting a problem |
| `Plain --tour <folder> samples/elements.md` | For design work, not a check: drives the real app through a fixed list of states (tabs, light and dark, System Sans, the caret on markers, a table's menu, the list of headings, notes, what changed, merging, the save question, find, the shortcuts, Welcome, About, a copy button, YAML, an untitled tab, a table with two long columns in a wide and a narrow window, the text at 18 pt light and dark and at 11 pt, the ⌘K palette and the `/` menu, light and dark, two pictures dropped on a note) and saves a picture of the whole window in each, with `index.txt` saying what each shows. With `themes` after the file, only what a theme colors, in each theme, light and dark. With `yours`, the windows that make a theme, add one and change one of yours. Only in a test Mac: `scripts/testmac.sh logs/tour.log --tour <new folder> samples/elements.md` copies the pictures back to `<new folder>`; both exit 1 and name a state the tour could not reach. |
| `Plain --film <folder>` | Records a review and merge in the real app as numbered PNG frames and a `timeline.txt` with frame times and scene starts. Run the dev build in a test Mac with `scripts/testmac.sh logs/film.log --film <new folder>` to copy the footage back. Exit 1 means the recording did not finish. |
| `Plain --selftest` | Runs the real app and tests tabs, shortcuts, clicks, typing, saving, reloading, files that move, renaming a file, the size of the text, links, links with a line, the list of headings, the `/` menu and the ⌘K palette, adding a picture by paste, drop and `/`, mentioning a file with `@`, notes, what changed since a file was last seen, the review panel, themes and those of your own, About, feedback, the Welcome tab, YAML files, and `Plain --wait` with git |

`Plain` here is `dev/Plain.app/Contents/MacOS/Plain`, or the same path under `dist/`.

## About and feedback

About Plain shows the version and the commit, such as "Version 0.3 (cc9ec62)", and the licenses of swift-markdown, cmark and the themes' colors. Help > Send Feedback… opens a new issue in [clementrog/plain](https://github.com/clementrog/plain) in the browser, with the version, the commit, macOS and the Mac's model filled in. It needs a GitHub account. Your browser sends the report.

An agent reports a problem with `Plain --feedback` (`/Applications/Plain.app/Contents/MacOS/Plain --feedback` on someone's Mac). It prints the version, the commit, macOS and the model, and the `gh issue create` command that opens an issue in [clementrog/plain](https://github.com/clementrog/plain). It runs nothing itself: the agent sends the report. Anyone with a GitHub account can open an issue there, so nobody needs an invitation. Issues there are public, so the text tells the agent to leave out anything private.

## Known limits

- **Opening a tab** takes longer than the 30 ms hoped for on a 30 KB file. Reading, parsing and styling take a few milliseconds. The rest is macOS making and showing a window tab. See the numbers `./check.sh` prints.
- **The largest files** are styled off the main thread, so typing never waits for it. After a key, the styling of a 650 KB file catches up a moment later.
- **Tables.** A table whose rows do not all end the same way (some with a closing pipe, some without) is shown with dimmed pipes, the columns that fit lined up, and its long rows wrap from the left edge. In a very narrow window a long word, an address or code in a cell can break inside the word. Emoji and wide Asian characters can put a column out of line in a table that fits the window.
- **Tables in a very large file.** In a file over 100 KB, styling catches up a moment after each key. A table command, `/table` then Return, or a Tab in a table in that moment first styles the whole file again, so the table is found where it is now: time that depends on the file and the Mac. Elsewhere typing never waits. Two cases are left, both within about 30 ms of the previous key or paste: a table pasted that instant is not seen yet, so Tab types a tab (⌘Z takes it back); and a Tab in front matter that holds a `|` waits for styling.
- **Characters the font does not have**, such as emoji and Chinese or Japanese text, are drawn in a system fallback font.
- **Saving replaces the file** with a new one of the same name. A hard link to the old file keeps the old content. Plain keeps the file's permissions, extended attributes and access list, and refuses to save when it cannot: a file owned by someone else, a read-only file, a folder it cannot write to, a disk that cannot swap two files in one step or does not keep permissions (some USB sticks and network shares).
- **Another program saving the same file at the very same instant.** Plain makes its new file in a locked folder next to the document, puts it in place and takes the old one out in one step, then deletes the old one only after checking it is the version it had read. If it is not, the old one goes back and the save fails with a message. While this happens the old file is in the locked folder, where no other program can write. So a Mac app that saves the file within the same ten-thousandth of a second can get an error for its own save: nothing of it is written, and that app says so. Save again from that app. One case is not covered: a program that had the file open before the save and writes into it afterwards loses that write. The lock does not hold against a program running as root.
- **A folder named `<file>.kept-by-plain-XXXXXXXX`** appears next to a document for an instant during each save. If one stays, Plain was stopped in the middle of a save, or could not put a version back. It holds a version Plain did not delete, in `kept/`, and it is locked. To open it, type in Terminal `chmod u+rwx` followed by the folder. Compare the version with the document, then delete the folder yourself.
- **A symlinked file** opens under the name of the real file it points to. The link itself is never replaced.
- **A file moved while open** is followed, in Terminal, by an agent or in Finder, with or without unsaved edits. A move to the Trash or to another disk counts as a delete: the tab keeps its place, and a save writes the file there again. When only the file's folder moves, the tab takes the new place at the next save or change on disk, and keeps the old title until then. A backup made by renaming the file and writing a new one (Emacs's `file~`) is followed like a move: the tab stays with the file it had.
- **Merging an agent's write** goes by lines, then by words on lines you both changed: two changes with nothing unchanged between them are not merged, not even a comma of the agent's right after your word. Nor is a word or sign you both put in (or both took out) near each other where the words around it repeat, rather than risk it twice, nor two short lines next to each other both rewritten with the same signs ("B, yours." and "C, theirs."), nor a line the agent mostly rewrote with a word of yours in it: its marks would show your word as the agent's. Lines you both changed with over about 2,000 words on one side are not merged word by word. After ⌘Z takes the agent's part out, ⌘S writes your text over the agent's version without asking: you saw it and took it out. A write that adds or removes the byte order mark, or is not UTF-8, is not merged: the title says "Changed on disk, not merged" and the save asks which version to keep. A conflict is whole lines: the box shows which words differ, but there is no picking word by word. Over about 3,000 words on one side, or 2,000 lines, the box fills the whole lines rather than diffing them. Undoing the merge (Undo Changes from Disk) leaves its conflicts open. Typing while a merge is worked out starts it again, from the text with your keys.
- **A quote line written without its `>`** can keep some markers visible, because the parser reports such lines at the wrong position and Plain only hides what it can verify.
- **Copy buttons.** A first line of code long enough to reach the button goes under it. Code from a file with Windows line endings is copied with `\n` line endings.
- **Dollar signs.** On one line, `$` before a character that is not a space, up to a `$` that follows one and is not followed by a digit, is taken for math and shown as typed. So `$5 and $10` is two prices, but `$HOME and **$PATH**` is read as math up to the second `$`: its markers stay visible. Nothing is ever hidden by this.
- **YAML** has no syntax colours, a link in it is text that ⌘-click does not open, and Plain does not check that it is valid YAML.
- **What changed.** Plain tells your typing from an agent's change by where it lands. An edit that spans the edge of a change and the text around it, a paste or a deletion over both, is marked until the changes are found again a moment later. Undoing a put back brings its change back. Keep All with edits not saved takes the text in the tab as seen, and so does Keep for the text around the change. The struck old words of the change in focus sit on one character next to it (a space most of the time); next to a hidden marker or in a table's grid there is no room, and only Put back brings them back. In Markdown, Plain ignores changes made only of spaces or tabs, even the indent that nests a list item. `Plain --changes` knows of edits not saved only from the store: if Plain stopped without quitting and was started again, it may say a tab holds some for a file that is not open, until that file is opened again.
- **No full screen.** View > Enter Full Screen is gone and the green button zooms. Each tab is a window of its own, and another tab could not come to the front inside a full-screen space. Zoom (⌥-click the green button, or Window > Zoom) fills the screen instead.
- **The Window menu** lists the tab in front of each window, not every tab. There is no Merge All Windows or Move Tab to New Window: drag a tab out, or onto another window's row.
- **Dragging a window by its one-tab title** moves it with the pointer, without the system's snapping to screen edges; the empty part of the title bar still drags it the system's way.
- **Not there by choice:** a theme per tab, fetching images from the web, syntax colours in code, a file tree or a sidebar of headings, export, printing, spell check, smart typing (but for tables and Return in quotes, lists and code), reopening the last session's tabs.
