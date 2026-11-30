#!/bin/sh
# Makes dist/Plain-<version>.zip for someone else's Mac: Plain signed with the Developer ID and the
# hardened runtime, notarized by Apple and stapled, so macOS opens it without a warning. Only from a
# clean main. The Plain in dist/ is left as it is, and no other Plain.app stays on disk: macOS must
# not meet a second Plain. Notarizing sends the zipped app to Apple. It needs the notarytool profile
# plain-notary (or PLAIN_NOTARY_PROFILE), made once with
#   xcrun notarytool store-credentials plain-notary --apple-id <Apple ID> --team-id <Team ID>
# Set PLAIN_SIGN_IDENTITY for build.sh. Assignments in the ignored local.env file override the environment.
set -eu
cd "$(dirname "$0")"
if [ -f local.env ]; then
    set -a
    . ./local.env
    set +a
fi

[ "$(git branch --show-current)" = main ] || { echo "release.sh: only from main" >&2; exit 1; }
[ -z "$(git status --porcelain --untracked-files=normal)" ] \
    || { echo "release.sh: main has changes that are not committed" >&2; exit 1; }
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)
zip="dist/Plain-$version.zip"
# Two builds under one version could not be told apart by the version alone.
[ ! -e "$zip" ] || { echo "release.sh: $zip exists. Raise CFBundleShortVersionString in Resources/Info.plist first." >&2; exit 1; }
profile=${PLAIN_NOTARY_PROFILE:-plain-notary}

work=$(mktemp -d "${TMPDIR:-/tmp}/plain-release.XXXXXX")
trap 'rm -rf "$work"' EXIT
./build.sh --release "$work"
app="$work/Plain.app"

ditto -c -k --keepParent "$app" "$work/upload.zip"
xcrun notarytool submit "$work/upload.zip" --keychain-profile "$profile" --wait --output-format json > "$work/notary.json"
status=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get("status", ""))' "$work/notary.json")
echo "notarization: $status ($(cat "$work/notary.json"))"
[ "$status" = Accepted ] || { echo "release.sh: not accepted. Read why with: xcrun notarytool log <id> --keychain-profile $profile" >&2; exit 1; }
xcrun stapler staple "$app"
xcrun stapler validate "$app"

mkdir -p dist
ditto -c -k --keepParent "$app" "$work/Plain-$version.zip"
# What the friend gets, checked the way his Mac will: unzipped with the quarantine mark of a download.
mkdir "$work/check"
ditto -x -k "$work/Plain-$version.zip" "$work/check"
xattr -w com.apple.quarantine "0081;$(printf %x "$(date +%s)");release.sh;" "$work/check/Plain.app"
spctl --assess --type execute --verbose=2 "$work/check/Plain.app" 2>&1 | tee "$work/spctl.log"
grep -q "source=Notarized Developer ID" "$work/spctl.log" \
    || { echo "release.sh: Gatekeeper does not accept the app as notarized" >&2; exit 1; }
mv "$work/Plain-$version.zip" "$zip"
echo "released $zip: Plain $version, commit $(git rev-parse --short HEAD)"
