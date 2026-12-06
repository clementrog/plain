#!/bin/sh
# Run explicitly at landing, never as part of a build or test.
set -eu
cd "$(dirname "$0")/.."
swift build -c release --product plain-bridge
support="$HOME/Library/Application Support/PlainBridge"
agent="$HOME/Library/LaunchAgents/com.clementrog.plain-bridge.plist"
mkdir -p "$support" "$HOME/Library/LaunchAgents"
chmod 700 "$support"
install -m 700 .build/release/plain-bridge "$support/plain-bridge"
python3 - "$support" "$agent" <<'PY'
import plistlib,sys
support,agent=sys.argv[1:]
with open(agent,'wb') as f:
    plistlib.dump({'Label':'com.clementrog.plain-bridge','ProgramArguments':[support+'/plain-bridge'],
                  'RunAtLoad':True,'KeepAlive':True,'StandardOutPath':support+'/bridge.log',
                  'StandardErrorPath':support+'/bridge.log'},f)
PY
launchctl bootout "gui/$(id -u)" "$agent" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$agent"
echo "Installed plain-bridge. Run its --token command locally to pair."
