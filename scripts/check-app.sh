#!/usr/bin/env bash
set -euo pipefail

app=build/Browserer.app
helper="$app/Contents/Helpers/Browserer Settings.app"
codesign --verify --deep --strict "$app"
for arch in arm64 x86_64; do
    lipo "$app/Contents/MacOS/Browserer" -verify_arch "$arch"
    lipo "$helper/Contents/MacOS/BrowsererSettings" -verify_arch "$arch"
done

# Both About panels read these two strings. Local builds choose a timestamp at build time.
build="$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")"
expected="$(BUILD_NUMBER="${BUILD_NUMBER:-$build}" scripts/version.sh)"
for bundle in "$app" "$helper"; do
    plist="$bundle/Contents/Info.plist"
    version="$(plutil -extract CFBundleShortVersionString raw "$plist")-$(plutil -extract CFBundleVersion raw "$plist")"
    if [[ "$version" != "$expected" ]]; then
        echo "$bundle has version $version, expected $expected" >&2
        exit 1
    fi
    icon="$(plutil -extract CFBundleIconFile raw "$plist")"
    test -s "$bundle/Contents/Resources/$icon"
done
test -s "$helper/Contents/Resources/Wordmark.pdf"

# Sum file lengths, independent of filesystem block size and compression.
bytes=$(find "$app" -type f -exec stat -f %z {} + | awk '{ total += $1 } END { print total }')
echo "Universal bundle: $bytes bytes (limit 5000000)"
if (( bytes > 5000000 )); then
    echo "Browserer.app exceeds the 5 MB budget" >&2
    exit 1
fi
