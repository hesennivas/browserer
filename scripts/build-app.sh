#!/usr/bin/env bash
# Builds build/Browserer.app from the Swift package, with the Settings helper in
# Contents/Helpers/Browserer Settings.app. Release builds keep their debug symbols in
# $OUT_DIR/dSYMs and ship stripped binaries.
#
# Environment:
#   CONFIG         debug | release (default: release)
#   ARCHS          space-separated architectures (default: "arm64 x86_64", a universal binary)
#   BUILD_NUMBER   CFBundleVersion (default: current UTC timestamp). VERSION supplies the base.
#   SIGN_IDENTITY  codesign identity (default: "-", ad-hoc). A real identity enables the hardened runtime.
#   SIGN_KEYCHAIN  optional keychain containing the signing identity
#   OUT_DIR        output directory (default: build)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${CONFIG:-release}"
ARCHS="${ARCHS:-arm64 x86_64}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
OUT_DIR="${OUT_DIR:-$ROOT/build}"
APP="$OUT_DIR/Browserer.app"
HELPER="$APP/Contents/Helpers/Browserer Settings.app"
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

for product in Browserer BrowsererSettings; do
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
    strip -x "$APP/Contents/MacOS/Browserer" "$HELPER/Contents/MacOS/BrowsererSettings"
fi

# Sign inside out: the nested helper first, then the app, with the same identity and options.
sign_flags=(--force --sign "$SIGN_IDENTITY" --entitlements "$ENTITLEMENTS")
if [[ "$SIGN_IDENTITY" != "-" ]]; then
    sign_flags+=(--options runtime --timestamp)
    if [[ -n "${SIGN_KEYCHAIN:-}" ]]; then
        sign_flags+=(--keychain "$SIGN_KEYCHAIN")
    fi
fi
codesign "${sign_flags[@]}" "$HELPER"
codesign "${sign_flags[@]}" "$APP"
codesign --verify --deep --strict "$APP"

echo "$APP"
