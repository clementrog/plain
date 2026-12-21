#!/bin/sh
# Reports what rebuilding the daily app from main would change. Reads only.
set -eu
[ "$#" -le 1 ] || { echo "usage: ./release-check.sh [path/to/Plain.app]" >&2; exit 2; }
app=${1:-/Applications/Plain.app}
case "$app" in /*) ;; *) app="$PWD/$app" ;; esac
cd "$(dirname "$0")"
plist="$app/Contents/Info.plist"
binary="$app/Contents/MacOS/Plain"
[ -f "$plist" ] && [ -f "$binary" ] \
    || { echo "No $app to compare." >&2; exit 1; }
main=$(git rev-parse --verify 'refs/heads/main^{commit}')
echo "Rebuilding $app from main ($(git rev-parse --short "$main")) would include:"

commit=$(/usr/libexec/PlistBuddy -c 'Print :PlainBuildCommit' "$plist" 2>/dev/null || true)
if [ -n "$commit" ]; then
    echo "Installed build commit: $commit"
    dirty=$(/usr/libexec/PlistBuddy -c 'Print :PlainBuildDirty' "$plist" 2>/dev/null || echo unknown)
    case "$dirty" in
        true) echo "Built with uncommitted changes; those changes cannot be listed from git." ;;
        false) ;;
        *) echo "Whether the build had uncommitted changes is unknown." ;;
    esac
    commit=$(git rev-parse --verify --end-of-options "$commit^{commit}" 2>/dev/null) \
        || { echo "The installed commit is not in this repository; cannot list later commits." >&2; exit 1; }
    if ! git merge-base --is-ancestor "$commit" "$main"; then
        echo "The installed commit is not an ancestor of main; rebuilding also removes changes unique to that build."
    fi
    echo "Commits on main not in the installed commit (oldest first):"
    changes=$(git --no-pager log --reverse --format='%h %s' "$commit..$main" --)
else
    built=$(stat -f '%m' "$binary")
    date=$(date -u -r "$built" '+%Y-%m-%dT%H:%M:%SZ')
    echo "Installed build commit: unknown (built before commit recording)."
    echo "Estimated build time: $date (executable modification time)."
    echo "Commits on main after that time, by commit date (oldest first; estimate):"
    changes=$(git --no-pager log --reverse --format='%h %s' --since-as-filter="$date" "$main" --)
fi
if [ -n "$changes" ]; then
    printf '%s\n' "$changes"
else
    echo "(none)"
fi
