#!/usr/bin/env bash
# Builds build/Browserer.app from the Swift package.
#
# Environment:
#   CONFIG         debug | release (default: release)
#   ARCHS          space-separated architectures (default: "arm64 x86_64", a universal binary)
#   VERSION        CFBundleShortVersionString (default: from Config/Info.plist)
#   BUILD_NUMBER   CFBundleVersion (default: from Config/Info.plist)
#   SIGN_IDENTITY  codesign identity (default: "-", ad-hoc). A real identity enables the hardened runtime.
#   OUT_DIR        output directory (default: build)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${CONFIG:-release}"
ARCHS="${ARCHS:-arm64 x86_64}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
OUT_DIR="${OUT_DIR:-$ROOT/build}"
APP="$OUT_DIR/Browserer.app"
PLIST_SRC="$ROOT/Config/Info.plist"
ENTITLEMENTS="$ROOT/Config/Browserer.entitlements"

arch_flags=()
for arch in $ARCHS; do arch_flags+=(--arch "$arch"); done

swift build --package-path "$ROOT" -c "$CONFIG" "${arch_flags[@]}" --product Browserer
BIN_DIR="$(swift build --package-path "$ROOT" -c "$CONFIG" "${arch_flags[@]}" --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Browserer" "$APP/Contents/MacOS/Browserer"
cp "$PLIST_SRC" "$APP/Contents/Info.plist"
if [[ -n "${VERSION:-}" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
fi
if [[ -n "${BUILD_NUMBER:-}" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"
fi
# App resources live in Resources/ and are copied as-is. SwiftPM resource bundles are not used:
# their generated accessor looks next to the .app instead of inside Contents/Resources.
if [[ -d "$ROOT/Resources" ]]; then
    cp -R "$ROOT/Resources/." "$APP/Contents/Resources/"
fi
printf 'APPL????' > "$APP/Contents/PkgInfo"

sign_flags=(--force --sign "$SIGN_IDENTITY" --entitlements "$ENTITLEMENTS")
if [[ "$SIGN_IDENTITY" != "-" ]]; then
    sign_flags+=(--options runtime --timestamp)
fi
codesign "${sign_flags[@]}" "$APP"
codesign --verify --strict "$APP"

echo "$APP"
