#!/bin/sh
# Checks the dev build and writes full output to logs/. Uses the samples unless PLAIN_REAL_FILES is set.
# The self-test and speed run use a test Mac by default and are skipped if it is unavailable.
# --no-wait alone skips both window checks. --here runs on the local screen, waiting for it to be idle
# before the self-test unless --no-wait was also passed.
# Assignments in the ignored local.env file override the environment.
set -u
cd "$(dirname "$0")"
if [ -f local.env ]; then
    set -a
    . ./local.env
    set +a
fi
mkdir -p logs
BIN=dev/Plain.app/Contents/MacOS/Plain
failed=""
not_run=""

note() { echo "$*" | tee -a logs/check.log; }
idle() { ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {print int($NF/1000000000); exit}'; }
locked() { ioreg -n Root -d1 | grep -q '"CGSSessionScreenIsLocked"=Yes'; }
busy() { locked || [ "$(idle)" -lt "${PLAIN_IDLE_WAIT:-180}" ]; }
nowait=""
here=""
for arg in "$@"; do
    case "$arg" in
        --no-wait) nowait=1 ;;
        --here) here=1 ;;
        *) echo "usage: ./check.sh [--here] [--no-wait]"; exit 2 ;;
    esac
done

: > logs/check.log
note "CHECK START: $(date) on $(git branch --show-current 2>/dev/null) $(git rev-parse --short HEAD 2>/dev/null)"

swift scripts/default-app.swift > logs/default-app-before.log 2>&1 || failed="$failed default-app-before"
note "before: $(tail -1 logs/default-app-before.log)"

./build.sh --dev > logs/build.log 2>&1
build=$?
note "BUILD: ./build.sh --dev exit $build, $(ls -d dev/Plain.app 2>/dev/null || echo 'no dev/Plain.app')"
[ $build -eq 0 ] || { note "CHECKS: FAILED (build)"; exit 1; }

# The bridge has its own tests, including a listener with temporary pairing credentials.
swift test --disable-automatic-resolution > logs/bridge.log 2>&1
bridge=$?
note "BRIDGE: swift test --disable-automatic-resolution exit $bridge (logs/bridge.log)"
[ $bridge -eq 0 ] || failed="$failed bridge"

# For the default run, repeat complete blocks from the element sample to make a large fixture.
if [ -z "${PLAIN_REAL_FILES:-}" ]; then
    fixture_dir=$(mktemp -d "${TMPDIR:-/tmp}/plain-check.XXXXXX") || { note "CHECKS: FAILED (fixture folder)"; exit 1; }
    trap 'rm -rf "$fixture_dir"' EXIT
    fixture="$fixture_dir/large.md"
    if ! python3 -I - "$fixture" <<'FIXTURE'
from pathlib import Path
from sys import argv

sample = Path('samples/elements.md').read_bytes()
body = b'\n' + sample.split(b'---\n', 2)[2].rstrip() + b'\n\n'
notes = Path('samples/notes.md').read_bytes().split(b'---\n', 2)[2]
Path(argv[1]).write_bytes(sample + b'\n\n' + notes + b'\n\n' + body * (1_000_000 // len(body)))
FIXTURE
    then note "CHECKS: FAILED (fixture)"; exit 1; fi
else
    set -f
    set -- $PLAIN_REAL_FILES
    set +f
fi

# Rebuild the list if a file vanished while the round trip read it.
roundtrip=1
for try in 1 2 3; do
    if [ -n "${PLAIN_REAL_FILES:-}" ]; then
        find "$@" \( -name node_modules -o -name .git -o -name .next -o -name dist -o -name build -o -name .venv -o -name vendor -o -name Pods -o -name DerivedData -o -name .build -o -name target \) -prune -o -type f -name '*.md' -mtime -30 -print > logs/input-files.txt 2>/dev/null
    else
        printf '%s\n' samples/*.md "$fixture" > logs/input-files.txt
    fi
    "$BIN" --roundtrip logs/input-files.txt > logs/roundtrip.log 2>&1
    roundtrip=$?
    note "$(tail -1 logs/roundtrip.log) (list: $(wc -l < logs/input-files.txt | tr -d ' ') paths, try $try, exit $roundtrip)"
    [ $roundtrip -eq 0 ] && break
    grep -q "^MISMATCH" logs/roundtrip.log && break
done
[ $roundtrip -eq 0 ] || failed="$failed roundtrip"

# Writing files: everything about a save that needs no window, in a temp folder.
"$BIN" --check-files > logs/files.log 2>&1 || failed="$failed files"
grep -E "^(FAIL|FAILED)" logs/files.log | tee -a logs/check.log
note "$(tail -1 logs/files.log)"

# Style assertions: every element of the "shown as" table, caret on the line and off it.
"$BIN" --check-styles > logs/styles.log 2>&1 || failed="$failed styles"
grep -E "^(FAIL|FAILED)" logs/styles.log | tee -a logs/check.log
note "$(tail -1 logs/styles.log)"

# What changed since a baseline: the diff, the marks, that they never change the text, and their speed.
"$BIN" --check-changes > logs/changes.log 2>&1 || failed="$failed changes"
grep -E "^(FAIL|FAILED)" logs/changes.log | tee -a logs/check.log
grep "^SPEED" logs/changes.log | tee -a logs/check.log
note "$(tail -1 logs/changes.log)"

# What Plain remembers of each file, the marks since it was last seen, and Plain --changes. In a temp folder.
"$BIN" --check-seen > logs/seen.log 2>&1 || failed="$failed seen"
grep -E "^(FAIL|FAILED)" logs/seen.log | tee -a logs/check.log
note "$(tail -1 logs/seen.log)"

# A write on disk merged into unsaved edits: the merge against git merge-file, then in a tab. In a temp folder.
"$BIN" --check-merge > logs/merge.log 2>&1 || failed="$failed merge"
grep -E "^(FAIL|FAILED)" logs/merge.log | tee -a logs/check.log
grep "^SPEED" logs/merge.log | tee -a logs/check.log
note "$(tail -1 logs/merge.log)"

# Send to Agent: the hook's record, the writer, the handoff file, the line, and the button with Rex and
# Codex answered by the check (nothing typed or queued anywhere). In a temp folder.
"$BIN" --check-handoff > logs/handoff.log 2>&1 || failed="$failed handoff"
grep -E "^(FAIL|FAILED)" logs/handoff.log | tee -a logs/check.log
note "$(tail -1 logs/handoff.log)"

# The iPhone's way to this Mac's files, on and off, with stand-ins for launchctl, Tailscale and the bridge.
# In made-up homes: this Mac's own bridge is neither read nor changed.
"$BIN" --check-phone > logs/phone.log 2>&1 || failed="$failed phone"
grep -E "^(FAIL|FAILED)" logs/phone.log | tee -a logs/check.log
note "$(tail -1 logs/phone.log)"

# The theme files: each reads, every word in it has the contrast it needs, a broken one says what is wrong, and
# Plain's own colours are those of before.
"$BIN" --check-themes > logs/themes.log 2>&1 || failed="$failed themes"
grep -E "^(FAIL|FAILED)" logs/themes.log | tee -a logs/check.log
note "$(tail -1 logs/themes.log)"

# What an agent reads to report a problem: this build, the Mac, and the command to run. No window.
# It goes to anyone's Mac, so it names no mail address.
"$BIN" --feedback > logs/feedback.log 2>&1 || failed="$failed feedback"
grep -q '^gh issue create --repo clementrog/plain ' logs/feedback.log \
    && grep -q '^Plain [0-9.]* ([0-9a-f]\{7\}' logs/feedback.log && ! grep -q '@' logs/feedback.log || failed="$failed feedback-text"
note "FEEDBACK: $(head -1 logs/feedback.log)"

# Pictures of a sample that holds every element, for the builder to look at.
"$BIN" --render samples/elements.md logs/elements-light.png > logs/render.log 2>&1 || failed="$failed render-light"
"$BIN" --render samples/elements.md logs/elements-dark.png --dark --caret 262 >> logs/render.log 2>&1 || failed="$failed render-dark"
"$BIN" --render samples/elements.md logs/elements-sans-light.png --sans >> logs/render.log 2>&1 || failed="$failed render-sans-light"
"$BIN" --render samples/elements.md logs/elements-sans-dark.png --sans --dark --caret 262 >> logs/render.log 2>&1 || failed="$failed render-sans-dark"
# The Welcome tab, the first thing someone new sees.
"$BIN" --render Resources/Welcome.md logs/welcome-light.png --width 860 >> logs/render.log 2>&1 || failed="$failed render-welcome-light"
"$BIN" --render Resources/Welcome.md logs/welcome-dark.png --width 860 --dark >> logs/render.log 2>&1 || failed="$failed render-welcome-dark"
# The marks of what changed since an older version, light, and dark with what a red mark holds.
"$BIN" --render samples/changes-after.md logs/changes-light.png --baseline samples/changes-before.md >> logs/render.log 2>&1 || failed="$failed render-changes-light"
"$BIN" --render samples/changes-after.md logs/changes-dark.png --baseline samples/changes-before.md --dark --hover 0 >> logs/render.log 2>&1 || failed="$failed render-changes-dark"
# Notes for an agent: in a paragraph, a heading, a list, a cell, on their own line; text in code and front matter.
"$BIN" --render samples/notes.md logs/notes-light.png --note 1 >> logs/render.log 2>&1 || failed="$failed render-notes-light"
"$BIN" --render samples/notes.md logs/notes-dark.png --dark --caret 120 >> logs/render.log 2>&1 || failed="$failed render-notes-dark"
"$BIN" --render samples/notes.md logs/notes-sans-light.png --sans >> logs/render.log 2>&1 || failed="$failed render-notes-sans-light"
"$BIN" --render samples/notes.md logs/notes-sans-dark.png --sans --dark --note 3 >> logs/render.log 2>&1 || failed="$failed render-notes-sans-dark"
# An Excalidraw drawing under its line, and what an agent sees of the file.
"$BIN" --render samples/diagram.md logs/diagram-light.png --width 860 >> logs/render.log 2>&1 || failed="$failed render-diagram-light"
"$BIN" --render samples/diagram.md logs/diagram-dark.png --width 860 --dark --caret 100 >> logs/render.log 2>&1 || failed="$failed render-diagram-dark"
"$BIN" --diagram samples/flow.excalidraw logs/flow.png > logs/diagram.log 2>&1 && ! grep -q '^CHECK' logs/diagram.log || failed="$failed diagram"
note "$(head -1 logs/diagram.log)"
for n in 1 2 3 4 5 6 7 8 9 10 11 12 13 14; do note "$(sed -n ${n}p logs/render.log)"; done

# Pictures starting at a table. With custom folders, keep the five-project selection.
python3 -I - "${PLAIN_REAL_FILES:-}" > logs/table-files.txt <<'PICK' || failed="$failed table-selection"
import os
import sys

custom = bool(sys.argv[1])
picked, seen = [], set()
for path in open('logs/input-files.txt').read().splitlines():
    if not custom and not path.startswith('samples/'): continue
    try:
        if custom and not 1500 <= os.path.getsize(path) <= 60000: continue
        head = open(path, encoding='utf-8').read().split('\n')[:70]
    except Exception:
        continue
    rows = [i for i, line in enumerate(head) if line.lstrip().startswith('|')]
    project = '/'.join(path.split('/')[:5])
    if custom and (len(rows) < 6 or project in seen): continue
    if len(rows) < 3: continue
    seen.add(project)
    picked.append('%d\t%s' % (max(1, rows[0] - 1), path))
    if custom and len(picked) == 5: break
print('\n'.join(picked))
PICK
n=0
table_prefix=sample-table
[ -z "${PLAIN_REAL_FILES:-}" ] || table_prefix=real-table
while IFS="$(printf '\t')" read -r line file; do
    [ -n "$file" ] || continue
    n=$((n + 1))
    "$BIN" --render "$file" "logs/$table_prefix-$n.png" --width 860 --max-height 560 --top-line "$line" >> logs/render.log 2>&1 || failed="$failed render-table-$n"
    "$BIN" --render "$file" "logs/$table_prefix-$n-sans.png" --sans --width 860 --max-height 560 --top-line "$line" >> logs/render.log 2>&1 || failed="$failed render-table-$n-sans"
done < logs/table-files.txt
note "TABLE PICTURES: $n files drawn to logs/$table_prefix-N.png and logs/$table_prefix-N-sans.png (which ones: logs/table-files.txt)"
if [ "$table_prefix" = real-table ]; then
    [ $n -eq 5 ] || failed="$failed table-pictures"
else
    [ $n -gt 0 ] || failed="$failed table-pictures"
fi

# Window checks. The only route to the local screen is --here.
where=""
status=6
attempt=0
if [ -n "$here" ]; then
    where="local Mac"
    while :; do
        attempt=$((attempt + 1))
        waited=0
        while [ -z "$nowait" ] && busy && [ $waited -lt 28800 ]; do sleep 5; waited=$((waited + 5)); done
        [ $waited -gt 0 ] && note "self-test waited ${waited}s for the Mac to be unlocked and idle"
        if busy; then
            status=6
            if locked; then echo "SELFTEST: NOT RUN, the screen is locked" > logs/selftest.log
            else echo "SELFTEST: NOT RUN, the Mac is in use" > logs/selftest.log; fi
            break
        fi
        pkill -f "$BIN --selftest" 2>/dev/null
        "$BIN" --selftest > logs/selftest.log 2>&1
        status=$?
        [ $status -ne 5 ] && break
        cp logs/selftest.log "logs/selftest-interrupted-$attempt.log"
        note "self-test attempt $attempt: $(tail -1 logs/selftest.log)"
        [ $attempt -ge 30 ] && break
    done
elif [ -n "$nowait" ]; then
    echo "SELFTEST: NOT RUN, --no-wait without --here" > logs/selftest.log
else
    while :; do
        attempt=$((attempt + 1))
        scripts/testmac.sh logs/selftest.log --selftest > logs/testmac.log 2>&1
        testmac=$?
        [ $testmac -eq 4 ] && [ $attempt -lt 2 ] && { note "test Mac: $(tail -1 logs/testmac.log), trying again"; continue; }
        [ $testmac -eq 0 ] && grep -q "^SELFTEST: INTERRUPTED" logs/selftest.log && [ $attempt -lt 2 ] && continue
        break
    done
    note "$(tail -1 logs/testmac.log)"
    case "$testmac" in
        0) where="test Mac"; status=0 ;;
        2) echo "SELFTEST: NOT RUN, no test Mac available" > logs/selftest.log ;;
        *) echo "SELFTEST: NOT RUN, the test Mac failed (logs/testmac.log)" > logs/selftest.log
           status=1 ;;
    esac
fi
if grep -q "^SELFTEST: NOT RUN" logs/selftest.log && [ $status -eq 6 ]; then
    not_run="$not_run self-test"
    note "$(tail -1 logs/selftest.log)"
else
    grep -q "^SELFTEST: [0-9]* passed, 0 failed" logs/selftest.log || status=1
    [ $status -eq 0 ] || failed="$failed self-test"
    grep -E "^(FAIL|FAILED)" logs/selftest.log | tee -a logs/check.log
    note "$(tail -1 logs/selftest.log) (attempt $attempt, exit $status)"
fi

# Speed opens the largest input and the one closest to 30 KB. The targets are informational.
if [ -z "$where" ]; then
    not_run="$not_run speed"
    echo "SPEED: NOT RUN" > logs/bench.log
    note "$(cat logs/bench.log)"
else
    large=$(tr '\n' '\0' < logs/input-files.txt | xargs -0 stat -f '%z %N' 2>/dev/null | sort -n | tail -1 | cut -d' ' -f2-)
    medium=$(tr '\n' '\0' < logs/input-files.txt | xargs -0 stat -f '%z %N' 2>/dev/null | awk '{ d = $1 - 30000; if (d < 0) d = -d; print d, $0 }' | sort -n | head -1 | cut -d' ' -f3-)
    if [ "$where" = "test Mac" ]; then
        scripts/testmac.sh logs/bench.log --bench "$large" "$medium" > logs/testmac-bench.log 2>&1
        speed=$?
    else
        "$BIN" --bench "$large" "$medium" > logs/bench.log 2> logs/bench.err
        speed=$?
    fi
    if [ "$where" = "test Mac" ] && [ $speed -eq 2 ]; then
        not_run="$not_run speed"
        echo "SPEED: NOT RUN, no test Mac available" > logs/bench.log
        note "$(cat logs/bench.log)"
    else
        [ $speed -eq 0 ] || failed="$failed speed"
        grep "^BENCH" logs/bench.log | tee -a logs/check.log
        grep -q "^BENCH: [0-9] of 4" logs/bench.log || failed="$failed speed-output"
    fi
fi

swift scripts/default-app.swift > logs/default-app-after.log 2>&1 || failed="$failed default-app-after"
note "after: $(tail -1 logs/default-app-after.log)"
# No check changes the default app for .md.
[ "$(tail -1 logs/default-app-before.log)" = "$(tail -1 logs/default-app-after.log)" ] || failed="$failed default-app-changed"

if [ -n "$failed" ]; then note "CHECKS: FAILED:$failed  $(date)"; exit 1; fi
if [ -n "$not_run" ]; then note "CHECKS: INCOMPLETE: what ran passed, not run:$not_run"; exit 3; fi
note "CHECKS: ALL PASSED  $(date)"
