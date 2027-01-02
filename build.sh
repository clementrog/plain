#!/bin/sh
# Builds dist/Plain.app, signed ad hoc. Nothing is installed anywhere else.
# With --dev it builds dev/Plain.app instead: the same code under another bundle id and name
# (com.clementrog.plain.dev, "Plain Dev"), which claims no file type and no link. The checks run on that one,
# so a check leaves the staged and installed copies alone.
# With --release <folder> it signs <folder>/Plain.app with PLAIN_SIGN_IDENTITY and the hardened runtime.
# Set the identity in the environment or in the ignored local.env file, whose assignments take precedence.
set -eu
cd "$(dirname "$0")"
if [ -f local.env ]; then
    set -a
    . ./local.env
    set +a
fi

mode=${1:-}
case "$mode" in
    "") APP="dist/Plain.app" ;;
    --dev) APP="dev/Plain.app" ;;
    --release)
        APP="${2:?usage: ./build.sh --release <folder>}/Plain.app"
        : "${PLAIN_SIGN_IDENTITY:?set PLAIN_SIGN_IDENTITY to your Developer ID signing identity}"
        ;;
    *) echo "usage: ./build.sh [--dev | --release <folder>]" >&2; exit 2 ;;
esac

# Even an explicit release folder must never turn this build into an install.
if [ "$(dirname "$APP")" -ef /Applications ]; then
    echo "build.sh: choose a staging folder outside /Applications" >&2
    exit 1
fi

# Older installs linked the daily app to dist. Even a dangling link would
# turn the next default build into an install.
if [ "$APP" -ef /Applications/Plain.app ] || { [ -z "$mode" ] && [ -L /Applications/Plain.app ]; }; then
    echo "build.sh: keep /Applications/Plain.app as a separate app before building $APP" >&2
    exit 1
fi

commit=$(git rev-parse --verify HEAD)
dirty=false
[ -z "$(git status --porcelain --untracked-files=normal)" ] || dirty=true

swift build -c release --arch arm64
BIN="$(swift build -c release --arch arm64 --show-bin-path)/Plain"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/Plain"
# What serves files to the iPhone. Plain runs a copy of it: see PhoneBridge.swift.
mkdir -p "$APP/Contents/Helpers"
cp "$(dirname "$BIN")/plain-bridge" "$APP/Contents/Helpers/plain-bridge"
cp Resources/Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :PlainBuildCommit string $commit" \
    -c "Add :PlainBuildDirty bool $dirty" "$APP/Contents/Info.plist"
if [ "$mode" = "--dev" ]; then
    plist="$APP/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.clementrog.plain.dev" \
        -c "Set :CFBundleName Plain Dev" -c "Set :CFBundleDisplayName Plain Dev" \
        -c "Set :CFBundleDocumentTypes:0:LSHandlerRank None" \
        -c "Set :CFBundleDocumentTypes:1:LSHandlerRank None" \
        -c "Delete :CFBundleDocumentTypes:2" -c "Delete :CFBundleURLTypes" -c "Delete :UTExportedTypeDeclarations" "$plist"
fi

# Xcode's actool compiles the PNG layers in Resources/Plain.icon into Assets.car and Plain.icns.
# actool hands the work to a helper that resolves relative paths from its own folder, so
# every path is absolute. It also exits 0 when it finds no icon at all, so the two files are checked.
mkdir -p "$APP/Contents/Resources"
ICONTMP=$(mktemp -d "${TMPDIR:-/tmp}/plain-icon.XXXXXX")
xcrun actool "$PWD/Resources/Plain.icon" --compile "$(cd "$APP/Contents/Resources" && pwd)" --platform macosx \
    --minimum-deployment-target 26.0 --app-icon Plain \
    --output-partial-info-plist "$ICONTMP/partial.plist" --output-format human-readable-text > "$ICONTMP/actool.log" 2>&1 \
    || { cat "$ICONTMP/actool.log" >&2; exit 1; }
rm -rf "$ICONTMP"
[ -s "$APP/Contents/Resources/Assets.car" ] && [ -s "$APP/Contents/Resources/Plain.icns" ] \
    || { echo "actool made no icon from Resources/Plain.icon" >&2; exit 1; }
# The licenses of what Plain is built with go wherever Plain goes. About Plain shows them.
cp -R Resources/Licenses "$APP/Contents/Resources/Licenses"
# The text of the Welcome tab.
cp Resources/Welcome.md "$APP/Contents/Resources/Welcome.md"
# The colour themes of View > Theme, one file each. See ThemeFile.swift.
cp -R themes "$APP/Contents/Resources/themes"
# The plugin Plain adds to Rex. See RexPlugin.swift.
mkdir -p "$APP/Contents/Resources/rex"
cp Resources/rex/init.lua "$APP/Contents/Resources/rex/init.lua"
# The extension it adds to VS Code and Cursor. See CodeApp.swift.
cp -R Resources/vscode "$APP/Contents/Resources/vscode"
# The path a pane in a terminal runs by: the same program and resources, in a folder macOS does not take for the
# app. It names no kind of file and no link, so nothing is ever opened with it. See PaneSession.run.
PANE="$APP/Contents/Resources/Pane/Contents"
mkdir -p "$PANE/MacOS"
cp "$APP/Contents/Info.plist" "$PANE/Info.plist"
/usr/libexec/PlistBuddy -c "Delete :CFBundleDocumentTypes" "$PANE/Info.plist"
if [ "$mode" != "--dev" ]; then
    /usr/libexec/PlistBuddy -c "Delete :CFBundleURLTypes" -c "Delete :UTExportedTypeDeclarations" "$PANE/Info.plist"
fi
ln -s ../../../../MacOS/Plain "$PANE/MacOS/Plain"
ln -s ../.. "$PANE/Resources"
# What is inside is signed first: the app's own signature covers it.
sign() {
    if [ "$mode" = "--release" ]; then
        codesign --force --options runtime --timestamp --sign "$PLAIN_SIGN_IDENTITY" "$@"
    else
        codesign --force --sign - "$@"
    fi
}
sign --identifier com.clementrog.plain-bridge "$APP/Contents/Helpers/plain-bridge"
sign "$APP"
codesign --verify --deep --strict "$APP"
echo "built $APP"
