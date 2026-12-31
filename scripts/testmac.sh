#!/bin/sh
# Runs Plain Dev in a test Mac: a macOS virtual machine made by Tart from Cirrus Labs' macOS 26 image.
# The window checks (--selftest, --bench, --tour, --film) take the keyboard and the front of the screen, so they run
# there and never on this Mac's screen.
#
#   scripts/testmac.sh <log file> <Plain arguments...>
#   e.g. scripts/testmac.sh logs/selftest.log --selftest
#        scripts/testmac.sh logs/tour.log --tour logs/tour samples/elements.md
#        scripts/testmac.sh logs/film.log --film logs/film
#
# Every run uses a fresh copy of the image (a clone takes seconds and almost no disk) and deletes it at
# the end, so no state carries over between runs. An argument that names a file on this Mac is copied
# into the test Mac and replaced by the copy's path. Plain's output lands in <log file>.
# Exit: 0 when Plain ran (its own summary line says whether the checks passed), 1 when a tour or film
# did not finish, 2 when there is no test Mac to use (no tart, or no image), 4 when the test Mac did
# not start or Plain could not be run there.
set -u
cd "$(dirname "$0")/.."
IMAGE=ghcr.io/cirruslabs/macos-tahoe-base:latest
APP=dev/Plain.app
log=$1
shift
# No output from an earlier run may pass for this one's.
: > "$log"
rm -f "$log.err"
# Captures go in a new folder, so none from an earlier run passes for this one's.
previous=""
for arg in "$@"; do
    case "$previous" in
        --tour|--film)
            [ -n "$(ls -A "$arg" 2>/dev/null)" ] && { echo "TESTMAC: $arg is not empty, give ${previous#--} a new folder"; exit 4; }
            ;;
    esac
    previous=$arg
done

command -v tart > /dev/null && command -v sshpass > /dev/null \
    || { echo "TESTMAC: NOT AVAILABLE, needs tart and sshpass (brew install cirruslabs/cli/tart sshpass)"; exit 2; }
tart list --source oci --quiet 2>/dev/null | grep -qx "$IMAGE" \
    || { echo "TESTMAC: NOT AVAILABLE, no local image. Get it once with: tart pull $IMAGE"; exit 2; }
[ -x "$APP/Contents/MacOS/Plain" ] || { echo "TESTMAC: no $APP, run ./build.sh --dev first"; exit 4; }

# macOS lets two macOS virtual machines run at once. Other projects use Tart too: wait for a free one.
# Linux machines are not part of that limit, so they do not count.
running() {
    count=0
    for name in $(tart list --format json 2>/dev/null | python3 -I -c 'import json,sys; [print(v["Name"]) for v in json.load(sys.stdin) if v.get("Running")]'); do
        tart get "$name" --format json 2>/dev/null | grep -q '"OS" *: *"linux"' || count=$((count + 1))
    done
    echo $count
}
waited=0
while [ "$(running)" -ge 2 ] && [ $waited -lt 3600 ]; do
    [ $waited -eq 0 ] && echo "TESTMAC: two macOS virtual machines are already running, waiting for one to stop"
    sleep 15; waited=$((waited + 15))
done
[ "$(running)" -ge 2 ] && { echo "TESTMAC: two macOS virtual machines still running after an hour"; exit 4; }

vm="plain-testmac-$$"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/plain-testmac.XXXXXX")
cleanup() {
    tart stop "$vm" > /dev/null 2>&1
    tart delete "$vm" > /dev/null 2>&1
    rm -rf "$tmp"
}
trap cleanup EXIT
trap 'exit 4' INT TERM HUP

tart clone "$IMAGE" "$vm" || { echo "TESTMAC: could not copy the image"; exit 4; }
# Set up the VM's display. The film selects its HiDPI mode from inside Plain.
tart set "$vm" --display 1920x1080 > /dev/null
if [ "${1:-}" = "--film" ]; then
    tart set "$vm" --cpu 12 --memory 24576 > /dev/null \
        || { echo "TESTMAC: could not set the film VM's CPU and memory"; exit 4; }
fi
# Not connected to this Mac's microphone and speakers (it keeps a sound device that plays nowhere). Connected,
# its programs hang for 4 minutes when this Mac's audio service does not answer.
tart run --no-graphics --no-clipboard --no-audio "$vm" > "$tmp/run.log" 2>&1 &

# Cirrus Labs' image has one user, admin, password admin, logged in on its screen. The machine is only
# reachable from this Mac. The password logs in once, to add a key made for this run; every other
# command uses that key, since password logins fail now and then while the machine starts.
ssh_options="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5"
ssh-keygen -q -t ed25519 -N '' -f "$tmp/key" || { echo "TESTMAC: could not make a key"; exit 4; }
remote() { ssh $ssh_options -o IdentitiesOnly=yes -o PasswordAuthentication=no -i "$tmp/key" "admin@$ip" "$@"; }
ip=""
for _ in $(seq 1 90); do
    ip=$(tart ip "$vm" 2>/dev/null) \
        && sshpass -p admin ssh $ssh_options -o PubkeyAuthentication=no "admin@$ip" \
            'mkdir -p .ssh && cat >> .ssh/authorized_keys && chmod 600 .ssh/authorized_keys' < "$tmp/key.pub" 2>/dev/null \
        && remote true 2>/dev/null && break
    ip=""
    sleep 2
done
[ -n "$ip" ] || { echo "TESTMAC: the test Mac did not start"; cat "$tmp/run.log"; exit 4; }
# SSH answers before the screen session is ready. Apps can be opened once the Dock runs in it.
for _ in $(seq 1 60); do remote 'pgrep -xq Dock' && break; sleep 2; done
remote 'pgrep -xq Dock' || { echo "TESTMAC: the test Mac's screen session did not start"; exit 4; }

tar -C "$(dirname "$APP")" -czf - "$(basename "$APP")" | remote 'mkdir -p plain/files && tar -C plain -xzf -' \
    || { echo "TESTMAC: could not copy $APP"; exit 4; }

# Files named on the command line go in too, under a number so two with the same name do not collide.
# `--tour <folder>` and `--film <folder>` write in the test Mac and copy the output back at the end.
n=0
args=""
capture=""
folder=""
previous=""
for arg in "$@"; do
    if [ "$previous" = "--tour" ] || [ "$previous" = "--film" ]; then
        capture=${previous#--}
        folder=$arg
        arg="/Users/admin/plain/$capture"
        remote "mkdir -p plain/$capture" || { echo "TESTMAC: could not make the $capture folder"; exit 4; }
    elif [ -f "$arg" ]; then
        n=$((n + 1))
        # Only safe characters in the name: it goes into a command run in the test Mac.
        target="plain/files/$n-$(basename "$arg" | LC_ALL=C tr -c 'A-Za-z0-9._-\n' '_')"
        remote "cat > '$target'" < "$arg" || { echo "TESTMAC: could not copy $arg"; exit 4; }
        arg="/Users/admin/$target"
    fi
    args="$args '$(printf '%s' "$arg" | sed "s/'/'\\\\''/g")'"
    previous=$arg
done

# `open` starts it in the test Mac's screen session, where it can come to the front. -W waits for it.
remote "open -W -n --stdout /Users/admin/plain/out.log --stderr /Users/admin/plain/err.log -a /Users/admin/plain/Plain.app --args $args" \
    || { echo "TESTMAC: Plain could not be run"; exit 4; }
remote 'cat plain/out.log' > "$log" && remote 'cat plain/err.log' > "$log.err" \
    || { echo "TESTMAC: could not read Plain's output"; exit 4; }
if [ -n "$capture" ]; then
    mkdir -p "$folder" && remote "tar -C plain/$capture -cf - ." | tar -C "$folder" -xf - \
        || { echo "TESTMAC: could not copy the $capture's pictures back"; exit 4; }
fi
echo "TESTMAC: ran $* in a test Mac, $(remote 'sw_vers -productVersion')"
# `open` does not pass on Plain's exit status. The capture's last line says whether it finished.
case "$capture" in
    tour) summary='^TOUR: [0-9]+ pictures in [^,]*$' ;;
    film) summary='^FILM: [1-9][0-9]* frames in .+$' ;;
esac
if [ -n "$capture" ] && ! tail -1 "$log" | grep -Eq "$summary"; then
    echo "TESTMAC: the $capture did not finish: $(tail -1 "$log")"
    exit 1
fi
exit 0
