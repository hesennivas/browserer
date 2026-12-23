#!/usr/bin/env bash
# Builds build/Browserer.app from the Swift package, with the Settings helper in
# Contents/Helpers/Browserer Settings.app, and the updater (libBrowsererUpdates.dylib and Sparkle)
# in Contents/Frameworks. Release builds keep
# their debug symbols in $OUT_DIR/dSYMs and ship stripped binaries.
#
# Environment:
#   CONFIG         debug | release (default: release)
#   ARCHS          space-separated architectures (default: "arm64 x86_64", a universal binary)
#   BUILD_NUMBER   CFBundleVersion (default: current UTC timestamp). VERSION supplies the base.
#   SIGN_IDENTITY  codesign identity (default: "-", ad-hoc). A real identity enables the hardened runtime.
#   SIGN_KEYCHAIN  optional keychain containing the signing identity
#   OUT_DIR        output directory (default: build)
#   UPDATE_PUBLIC_KEY  overrides SUPublicEDKey, the public update signing key in Config/Info.plist
#   UPDATE_FEED_URL    overrides SUFeedURL, e.g. a local feed for rehearsing an update
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${CONFIG:-release}"
ARCHS="${ARCHS:-arm64 x86_64}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
OUT_DIR="${OUT_DIR:-$ROOT/build}"
APP="$OUT_DIR/Browserer.app"
HELPER="$APP/Contents/Helpers/Browserer Settings.app"
FRAMEWORKS="$APP/Contents/Frameworks"
SPARKLE="$FRAMEWORKS/Sparkle.framework"
UPDATES="$FRAMEWORKS/libBrowsererUpdates.dylib"
DSYM_DIR="$OUT_DIR/dSYMs"
PLIST_SRC="$ROOT/Config/Info.plist"
HELPER_PLIST_SRC="$ROOT/Config/Settings-Info.plist"
ENTITLEMENTS="$ROOT/Config/Browserer.entitlements"
version="$("$ROOT/scripts/version.sh")"

build_flags=()
for arch in $ARCHS; do build_flags+=(--arch "$arch"); done

if [[ "$CONFIG" == "release" ]]; then
    build_flags+=(-Xswiftc -Osize)
fi

if [[ "${CI:-}" == "true" ]]; then
    build_flags+=(-Xswiftc -warnings-as-errors)
fi

for product in Browserer BrowsererSettings BrowsererUpdates; do
    swift build --package-path "$ROOT" -c "$CONFIG" "${build_flags[@]}" --product "$product"
done
BIN_DIR="$(swift build --package-path "$ROOT" -c "$CONFIG" "${build_flags[@]}" --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$HELPER/Contents/MacOS" "$HELPER/Contents/Resources"
cp "$BIN_DIR/Browserer" "$APP/Contents/MacOS/Browserer"
cp "$BIN_DIR/BrowsererSettings" "$HELPER/Contents/MacOS/BrowsererSettings"
cp "$PLIST_SRC" "$APP/Contents/Info.plist"
cp "$HELPER_PLIST_SRC" "$HELPER/Contents/Info.plist"
for bundle in "$APP" "$HELPER"; do
    plutil -insert CFBundleShortVersionString -string "${version%-*}" "$bundle/Contents/Info.plist"
    plutil -insert CFBundleVersion -string "${version##*-}" "$bundle/Contents/Info.plist"
done
if [[ -n "${UPDATE_PUBLIC_KEY:-}" ]]; then
    plutil -replace SUPublicEDKey -string "$UPDATE_PUBLIC_KEY" "$APP/Contents/Info.plist"
fi
if [[ -n "${UPDATE_FEED_URL:-}" ]]; then
    plutil -replace SUFeedURL -string "$UPDATE_FEED_URL" "$APP/Contents/Info.plist"
fi

# The updater, which the app loads after launch, and Sparkle, which only the updater links.
# Sparkle is trimmed to what a non-sandboxed app runs: its XPC services are for sandboxed apps,
# headers and modules are for compiling, and browserer is English only, so the framework's other
# localizations would never load.
mkdir -p "$FRAMEWORKS"
cp "$BIN_DIR/libBrowsererUpdates.dylib" "$UPDATES"
ditto "$BIN_DIR/Sparkle.framework" "$SPARKLE"
for item in XPCServices Headers PrivateHeaders Modules; do
    rm -rf "${SPARKLE:?}/$item" "${SPARKLE:?}/Versions/B/$item"
done
find "$SPARKLE/Versions/B/Resources" -name '*.lproj' ! -name Base.lproj -prune -exec rm -rf {} +
# SwiftPM leaves build-machine paths in the runpath lists (once per architecture). Look only
# inside the bundle: the app links nothing from it, the updater finds Sparkle next to itself.
set_rpath() {
    otool -l "$1" | awk '$1 == "cmd" && $2 == "LC_RPATH" { getline; getline; print $2 }' | sort -u |
        while read -r rpath; do install_name_tool -delete_rpath "$rpath" "$1"; done
    if [[ -n "${2:-}" ]]; then install_name_tool -add_rpath "$2" "$1"; fi
}
set_rpath "$APP/Contents/MacOS/Browserer"
set_rpath "$UPDATES" @loader_path
# App resources live in Resources/ and are copied as-is. SwiftPM resource bundles are not used:
# their generated accessor looks next to the .app instead of inside Contents/Resources.
if [[ -d "$ROOT/Resources" ]]; then
    cp -R "$ROOT/Resources/." "$APP/Contents/Resources/"
fi
cp "$ROOT/Resources/AppIcon.icns" "$HELPER/Contents/Resources/"
cp "$ROOT/Config/Wordmark.pdf" "$HELPER/Contents/Resources/"
printf 'APPL????' > "$APP/Contents/PkgInfo"
printf 'APPL????' > "$HELPER/Contents/PkgInfo"

# Release: keep the symbols next to the app (for symbolicating crash reports), not inside it,
# then strip local symbols from the shipped binaries. Debug builds stay unstripped.
if [[ "$CONFIG" == "release" ]]; then
    rm -rf "$DSYM_DIR"
    mkdir -p "$DSYM_DIR"
    dsymutil "$BIN_DIR/Browserer" -o "$DSYM_DIR/Browserer.app.dSYM"
    dsymutil "$BIN_DIR/BrowsererSettings" -o "$DSYM_DIR/Browserer Settings.app.dSYM"
    dsymutil "$BIN_DIR/libBrowsererUpdates.dylib" -o "$DSYM_DIR/libBrowsererUpdates.dylib.dSYM"
    if [[ -d "$BIN_DIR/Sparkle.framework.dSYM" ]]; then
        ditto "$BIN_DIR/Sparkle.framework.dSYM" "$DSYM_DIR/Sparkle.framework.dSYM"
    fi
    strip -x "$APP/Contents/MacOS/Browserer" "$HELPER/Contents/MacOS/BrowsererSettings" "$UPDATES"
fi

# macOS gives an app the Liquid Glass design only when its binary says it was built with the
# macOS 26 SDK or later. SwiftPM can record the minimum system version instead, so state both. Not
# with linker flags: toolchains differ in how they pass those on.
min_version="$(plutil -extract LSMinimumSystemVersion raw "$PLIST_SRC")"
sdk_version="$(xcrun --sdk macosx --show-sdk-version)"
for binary in "$APP/Contents/MacOS/Browserer" "$HELPER/Contents/MacOS/BrowsererSettings" "$UPDATES"; do
    vtool -set-build-version macos "$min_version" "$sdk_version" -replace -output "$binary" "$binary"
done

# Sign inside out with the same identity and options: Sparkle's helper tools, its framework, the
# updater library, the Settings helper, then the app. Library code takes no entitlements. Never --deep.
framework_flags=(--force --sign "$SIGN_IDENTITY")
if [[ "$SIGN_IDENTITY" != "-" ]]; then
    framework_flags+=(--options runtime --timestamp)
    if [[ -n "${SIGN_KEYCHAIN:-}" ]]; then
        framework_flags+=(--keychain "$SIGN_KEYCHAIN")
    fi
fi
sign_flags=("${framework_flags[@]}" --entitlements "$ENTITLEMENTS")
codesign "${framework_flags[@]}" "$SPARKLE/Versions/B/Autoupdate"
codesign "${framework_flags[@]}" "$SPARKLE/Versions/B/Updater.app"
codesign "${framework_flags[@]}" "$SPARKLE"
codesign "${framework_flags[@]}" "$UPDATES"
codesign "${sign_flags[@]}" "$HELPER"
codesign "${sign_flags[@]}" "$APP"
codesign --verify --deep --strict "$APP"

echo "$APP"
