# Welcome to Plain

Plain shows Markdown without its markers, and the text stays the file, byte for byte. In **this bold word** the two stars are still there: click on this line and they show, dimmed.

## Reading and writing

- Type Markdown as usual. The styling follows as you type.
- Your edits are saved when you go to another tab or app, close the tab or quit, never while you type. ⌘S saves at once.
- When an agent rewrites a file you have open, Plain reloads it. If you are typing, it merges the two, and shows you both versions where you changed the same words.
- ⌘-click a link to open it: [the Markdown syntax](https://daringfireball.net/projects/markdown/syntax).
- YAML files, `.yml` and `.yaml`, open too. They are shown as typed, and Tab types two spaces.

## Tabs

Every file opens as a tab of one window. ⌘← and ⌘→ go to the previous and next tab, as in a terminal, so they do not go to the start and end of the line: ⌃A and ⌃E do. The ? at the top right lists every shortcut.

## What it draws

- [x] A done task
- [ ] A task to do

| Type | To get |
|---|---|
| `/table` then Return | A new table |
| Tab in a table | The next cell |

> A quote has a bar down its side.

```
A code block has a copy button at its top right.
```

The few settings there are fit in one small window: press ⌘,

## Make Plain your Markdown app

1. If Plain is not in Applications yet, quit it, drag it there, and open it from there.
2. In Finder, select any `.md` file and choose File > Get Info.
3. Under "Open with", pick Plain, then click "Change All…".

Do the same on a `.yml` file to open YAML in Plain too.

## Feedback

Help > Send Feedback… opens a new GitHub issue in your browser, with your version of Plain and your Mac filled in. Issues are public, so leave out anything private. Your coding agent can report a problem too: ask it to run `/Applications/Plain.app/Contents/MacOS/Plain --feedback` and do what it says.

This tab is not a file. ⌘W closes it, and Help > Welcome to Plain brings it back.
