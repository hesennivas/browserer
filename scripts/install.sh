#!/usr/bin/env bash
# Builds Browserer.app, replaces /Applications/Browserer.app and registers it with LaunchServices.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="${DEST:-/Applications/Browserer.app}"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

APP="$("$ROOT/scripts/build-app.sh" | tail -n 1)"

if pgrep -x BrowsererSettings >/dev/null; then
    osascript -e 'tell application id "com.hesennivas.browserer.settings" to quit' >/dev/null 2>&1 || true
fi
if pgrep -x Browserer >/dev/null; then
    osascript -e 'tell application id "com.hesennivas.browserer" to quit' >/dev/null 2>&1 || true
    for _ in {1..20}; do pgrep -x Browserer >/dev/null || break; sleep 0.1; done
    pkill -x Browserer || true
fi

rm -rf "$DEST"
ditto "$APP" "$DEST"
"$LSREGISTER" -f "$DEST"
echo "Installed $DEST"
