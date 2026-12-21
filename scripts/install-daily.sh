#!/bin/sh
# Replace the daily Mac app only after review, the full checks and ./build.sh.
set -eu
cd "$(dirname "$0")/.."
app=/Applications/Plain.app
stage=dist/Plain.app
stop() { echo "install-daily: $*" >&2; exit 1; }
field() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist"; }

[ "$#" -eq 0 ] || stop "usage: scripts/install-daily.sh"
[ "$(git branch --show-current)" = main ] || stop "only from main"
changes=$(git status --porcelain --untracked-files=normal)
[ -z "$changes" ] || stop "main has uncommitted changes"
commit=$(git rev-parse --verify HEAD)
[ ! -L dist ] || stop "dist must be a local folder"
for bundle in "$stage" "$app"; do
    [ ! -L "$bundle" ] && [ -x "$bundle/Contents/MacOS/Plain" ] &&
        [ "$(field "$bundle" CFBundleIdentifier)" = com.clementrog.plain ] &&
        [ "$(field "$bundle" CFBundleExecutable)" = Plain ] || stop "expected Plain at $bundle"
done
[ "$(field "$stage" PlainBuildCommit)" = "$commit" ] &&
    [ "$(field "$stage" PlainBuildDirty)" = false ] || stop "run ./build.sh on clean main first"
codesign --verify --strict "$stage"
if pgrep -f '^/Applications/Plain\.app/Contents/MacOS/Plain([[:space:]]|$)' >/dev/null; then
    stop "quit Plain before replacing it"
else
    [ "$?" -eq 1 ] || stop "could not check whether Plain is running"
fi

backup="dist/Plain-before-$(date +%Y%m%d-%H%M%S).zip"
[ ! -e "$backup" ] || stop "$backup already exists"
ditto -c -k --keepParent "$app" "$backup"
unzip -tq "$backup"
echo "Backup: $backup"

# A failed swap leaves the installed app intact. On success the old bundle is
# in our temporary folder and only its zip remains when we exit.
work=$(mktemp -d dist/.plain-install.XXXXXX)
trap 'rm -rf "$work"' EXIT
mv "$stage" "$work/Plain.app"
swift - "$work/Plain.app" "$app" <<'SWIFT'
import Darwin
let args = CommandLine.arguments
guard renamex_np(args[1], args[2], UInt32(RENAME_SWAP)) == 0 else {
    perror("Cannot swap Plain apps")
    exit(1)
}
SWIFT
echo "Installed $app at $commit"
