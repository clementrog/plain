# Plain

Last reviewed 2026-12-20

## What this is

Plain reads and edits Markdown and YAML on Mac and iPhone. The apps share PlainKit. The iPhone reaches files on a paired Mac through the bridge.

## Goals

Keep the original file safe. Save when the reader asks or leaves the file, never while they type. Merge unrelated edits and let the reader decide when changes overlap.

## Non-goals

A build or test must leave the installed app, default file associations and real pairing credentials alone.

## Checks

| Change | Command |
|---|---|
| Mac app or PlainKit | `./check.sh` |
| Bridge or file saves | `swift test --disable-automatic-resolution` |
| iPhone or shared editing code | `ios/bin/build` |

Run the bridge and iPhone checks separately. Both use port 7494, and `./check.sh` runs the bridge tests too.

A full Mac check exits 0 on success and 1 on failure. Exit 3 means checks were skipped, including the window checks with `--no-wait`. Only a complete pass counts for release.
