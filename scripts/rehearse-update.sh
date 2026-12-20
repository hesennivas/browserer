#!/usr/bin/env bash
# Rehearses an in-app update on this Mac, end to end, without publishing anything.
#
# Builds two versions signed with a throwaway update key, installs the older one in /Applications
# (replacing the installed browserer), and serves a signed feed offering the newer one from
# http://127.0.0.1:8123. Use "Check for Updates..." in the browserer menu (or Settings > General >
# Check Now), install, and see About browserer show the newer version. Ctrl-C stops the feed.
# Afterwards, `make install` puts a normal build back.
set -euo pipefail
cd "$(dirname "$0")/.."

port=8123
work=build/rehearsal
dest=/Applications/Browserer.app
if [[ "${1:-}" != --yes ]]; then
    read -r -p "This replaces $dest with a rehearsal build. Continue? [y/N] " answer
    [[ "$answer" == [yY] ]] || exit 1
fi

rm -rf "$work"
mkdir -p "$work/feed"
keys="$(swift scripts/ephemeral-update-key.swift)"
private_key="$(sed -n 1p <<< "$keys")"
export UPDATE_PUBLIC_KEY="$(sed -n 2p <<< "$keys")"
export UPDATE_FEED_URL="http://127.0.0.1:$port/appcast.xml"
old="$(date -u +%Y%m%d%H%M%S)"
new="$(date -u -v+1M +%Y%m%d%H%M%S)"
for build in "$old" "$new"; do
    OUT_DIR="$work/$build" BUILD_NUMBER="$build" scripts/build-app.sh > "$work/build-$build.log"
done

version="$(BUILD_NUMBER="$new" scripts/version.sh)"
ditto -c -k --keepParent "$work/$new/Browserer.app" "$work/feed/Browserer-$version.zip"
printf -- '- rehearsal update from %s to %s\n' "$old" "$new" > "$work/feed/Browserer-$version.md"
printf '%s' "$private_key" | .build/artifacts/sparkle/Sparkle/bin/generate_appcast --ed-key-file - \
    --download-url-prefix "http://127.0.0.1:$port/" --embed-release-notes "$work/feed"
unset private_key keys

if pgrep -x Browserer >/dev/null; then
    osascript -e 'tell application id "com.hesennivas.browserer" to quit' >/dev/null 2>&1 || pkill -x Browserer || true
    for _ in {1..20}; do pgrep -x Browserer >/dev/null || break; sleep 0.1; done
fi
rm -rf "$dest"
ditto "$work/$old/Browserer.app" "$dest"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$dest"
open "$dest"

echo
echo "Installed $(BUILD_NUMBER="$old" scripts/version.sh); the feed offers $version."
echo "Choose Check for Updates... in the browserer menu. Ctrl-C stops the feed; then run make install."
cd "$work/feed"
exec python3 -m http.server "$port" --bind 127.0.0.1
