#!/usr/bin/env bash
set -euo pipefail

app=build/Browserer.app
helper="$app/Contents/Helpers/Browserer Settings.app"
updates="$app/Contents/Frameworks/libBrowsererUpdates.dylib"
sparkle="$app/Contents/Frameworks/Sparkle.framework/Versions/B"
codesign --verify --deep --strict "$app"
for arch in arm64 x86_64; do
    for binary in "$app/Contents/MacOS/Browserer" "$helper/Contents/MacOS/BrowsererSettings" "$updates" \
                  "$sparkle/Sparkle" "$sparkle/Autoupdate" "$sparkle/Updater.app/Contents/MacOS/Updater"; do
        lipo "$binary" -verify_arch "$arch"
    done
done

# Binaries that record an older SDK get the pre-Liquid Glass design on macOS 26 and later.
for binary in "$app/Contents/MacOS/Browserer" "$helper/Contents/MacOS/BrowsererSettings"; do
    sdks="$(vtool -show-build "$binary" | awk '$1 == "sdk" { print $2 }')"
    for sdk in ${sdks:-0}; do
        if (( ${sdk%%.*} < 26 )); then
            echo "$binary records SDK $sdk; Liquid Glass needs 26 or later" >&2
            exit 1
        fi
    done
done

# Launch loads neither SwiftUI nor Sparkle: the app loads the updater library after launch, and
# only that library links Sparkle, from next to itself.
for binary in "$app/Contents/MacOS/Browserer" "$helper/Contents/MacOS/BrowsererSettings"; do
    if otool -L "$binary" | grep -qE 'Sparkle|BrowsererUpdates'; then
        echo "$binary must not link the updater" >&2
        exit 1
    fi
done
if otool -L "$app/Contents/MacOS/Browserer" | grep -q SwiftUI; then
    echo "Browserer must not link SwiftUI" >&2
    exit 1
fi
rpaths() { otool -l "$1" | awk '$1 == "cmd" && $2 == "LC_RPATH" { getline; getline; print $2 }' | sort -u; }
if [[ -n "$(rpaths "$app/Contents/MacOS/Browserer")" || "$(rpaths "$updates")" != @loader_path ]]; then
    echo "Runpaths must stay inside the bundle" >&2
    exit 1
fi
if [[ -e "$sparkle/XPCServices" ]]; then
    echo "Sparkle's XPC services are for sandboxed apps and must not ship" >&2
    exit 1
fi
plist="$app/Contents/Info.plist"
feed="$(plutil -extract SUFeedURL raw "$plist")"
for key in SUVerifyUpdateBeforeExtraction SURequireSignedFeed SURequireFeedBundleIdentifier; do
    if [[ "$(plutil -extract "$key" raw "$plist")" != true ]]; then
        echo "$key must be true" >&2
        exit 1
    fi
done
if [[ "$(plutil -extract SUAllowsPackageUpdates raw "$plist")" != false ]]; then
    echo "SUAllowsPackageUpdates must be false" >&2
    exit 1
fi
# A local rehearsal may serve its feed from this Mac; anything else must use https.
if [[ "$feed" != https://* && "$feed" != http://127.0.0.1[:/]* && "$feed" != http://localhost[:/]* ]]; then
    echo "SUFeedURL must use https: $feed" >&2
    exit 1
fi
if [[ "${REQUIRE_UPDATE_KEY:-}" == 1 && -z "$(plutil -extract SUPublicEDKey raw "$plist")" ]]; then
    echo "SUPublicEDKey is empty: this build could never update itself" >&2
    exit 1
fi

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
# 10 MB, measured on the CI toolchain that builds releases (about 300 KB larger than a local
# build). Sparkle accounts for about 2.2 MB.
limit=10000000
echo "Universal bundle: $bytes bytes (limit $limit)"
if (( bytes > limit )); then
    echo "Browserer.app exceeds the $limit byte budget" >&2
    exit 1
fi
