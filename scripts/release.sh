#!/usr/bin/env bash
# Build and package only. The workflow publishes the verified files separately.
#
# Besides the DMG and ZIP, this writes appcast.xml, the update feed: it names the ZIP, carries the
# release notes, and Sparkle's EdDSA key signs both the ZIP and the feed. A dry run without
# UPDATE_PRIVATE_KEY signs with a throwaway key and builds the app with its public half.
set -euo pipefail
cd "$(dirname "$0")/.."
repository="${GITHUB_REPOSITORY:-hesennivas/browserer}"

case "${1:-}" in
    --dry-run) signed=false ;;
    --sign)
        signed=true
        for secret in DEVELOPER_ID_P12_BASE64 DEVELOPER_ID_P12_PASSWORD DEVELOPER_ID_IDENTITY \
                      NOTARY_KEY_P8_BASE64 NOTARY_KEY_ID NOTARY_ISSUER_ID UPDATE_PRIVATE_KEY; do
            if [[ -z "${!secret:-}" ]]; then
                echo "::error::Missing required release secret $secret" >&2
                exit 1
            fi
        done
        if [[ "$DEVELOPER_ID_IDENTITY" != "Developer ID Application: "* ]]; then
            echo "::error::DEVELOPER_ID_IDENTITY must be a Developer ID Application identity" >&2
            exit 1
        fi
        if [[ -n "${UPDATE_PUBLIC_KEY:-}${UPDATE_FEED_URL:-}" ]]; then
            echo "::error::Releases use the update key and feed in Config/Info.plist, not overrides" >&2
            exit 1
        fi
        export REQUIRE_UPDATE_KEY=1
        ;;
    *) echo "Usage: $0 --dry-run | --sign" >&2; exit 1 ;;
esac

version="$(scripts/version.sh)"
export BUILD_NUMBER="${version##*-}"
echo "Building browserer $version"
app=build/Browserer.app
out="build/release/$version"
name="Browserer-$version"
mkdir -p "$out"
work="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/browserer.XXXXXXXX")"
export SIGN_KEYCHAIN="$work/signing.keychain-db"
volume="$work/volume"
mounted=false
search_list=()
while read -r keychain; do
    search_list+=("$(tr -d '"' <<< "$keychain")")
done < <(security list-keychains -d user)
cleanup() {
    if [[ -f "$SIGN_KEYCHAIN" ]]; then
        security list-keychains -d user -s ${search_list[@]+"${search_list[@]}"} || echo "::warning::Could not restore the keychain search list" >&2
        security delete-keychain "$SIGN_KEYCHAIN" || echo "::warning::Could not unregister temporary keychain" >&2
    fi
    if "$mounted"; then
        diskutil eject "$volume" || {
            echo "::warning::Could not eject $volume, leaving temporary directory in place" >&2
            return
        }
    fi
    rm -rf "$work"
}
trap cleanup EXIT

# The update key arrives as base64 text; it only ever goes to Sparkle's tools on standard input.
if [[ -z "${UPDATE_PRIVATE_KEY:-}" ]]; then
    keys="$(swift scripts/ephemeral-update-key.swift)"
    UPDATE_PRIVATE_KEY="$(sed -n 1p <<< "$keys")"
    UPDATE_PUBLIC_KEY="$(sed -n 2p <<< "$keys")"
    export UPDATE_PUBLIC_KEY
    unset keys
    echo "Dry run: signing the update with a throwaway key"
fi
sparkle_bin=.build/artifacts/sparkle/Sparkle/bin

export SIGN_IDENTITY=-
if "$signed"; then
    printf '%s' "$DEVELOPER_ID_P12_BASE64" | base64 -D > "$work/signing.p12"
    printf '%s' "$NOTARY_KEY_P8_BASE64" | base64 -D > "$work/key.p8"
    password="$(openssl rand -hex 32)"
    security create-keychain -p "$password" "$SIGN_KEYCHAIN"
    security set-keychain-settings -lut 7200 "$SIGN_KEYCHAIN"
    security unlock-keychain -p "$password" "$SIGN_KEYCHAIN"
    security import "$work/signing.p12" -k "$SIGN_KEYCHAIN" -P "$DEVELOPER_ID_P12_PASSWORD" -T /usr/bin/codesign
    # An exported .p12 often omits the intermediate certificate that makes the identity valid.
    curl -fsSL --retry 3 -o "$work/DeveloperIDG2CA.cer" https://www.apple.com/certificateauthority/DeveloperIDG2CA.cer
    security import "$work/DeveloperIDG2CA.cer" -k "$SIGN_KEYCHAIN"
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$SIGN_KEYCHAIN" >/dev/null
    # codesign looks identities up through the search list, even with --keychain.
    security list-keychains -d user -s "$SIGN_KEYCHAIN" ${search_list[@]+"${search_list[@]}"}
    unset password DEVELOPER_ID_P12_BASE64 DEVELOPER_ID_P12_PASSWORD NOTARY_KEY_P8_BASE64

    # Sign with the imported identity's hash, so only the certificate from the secret can match.
    identities="$(security find-identity -v -p codesigning "$SIGN_KEYCHAIN")"
    developer_ids="$(grep -F '"Developer ID Application: ' <<< "$identities" || true)"
    if [[ "$(grep -c . <<< "$developer_ids" || true)" != 1 ]]; then
        echo "::error::Expected one valid Developer ID Application identity in the certificate," \
             "found: $(tail -n 1 <<< "$identities")" >&2
        exit 1
    fi
    if [[ "$developer_ids" != *"\"$DEVELOPER_ID_IDENTITY\""* ]]; then
        echo "::error::DEVELOPER_ID_IDENTITY does not match the certificate's name;" \
             "compare it with: security find-identity -v -p codesigning" >&2
        exit 1
    fi
    SIGN_IDENTITY="$(awk '{ print $2 }' <<< "$developer_ids")"
    export SIGN_IDENTITY
fi

notarize() {
    local result
    result="$(xcrun notarytool submit "$1" --wait --output-format json \
        --key "$work/key.p8" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")"
    if [[ "$(jq -r .status <<< "$result")" != Accepted ]]; then
        echo "::error::Notarization failed for $1 (submission $(jq -r .id <<< "$result"))" >&2
        exit 1
    fi
    xcrun stapler staple "$2"
    xcrun stapler validate "$2"
}

make app
if "$signed"; then
    ditto -c -k --keepParent "$app" "$work/submit.zip"
    notarize "$work/submit.zip" "$app"
    spctl -a -vv -t exec "$app"
fi
scripts/check-app.sh

# Both downloads must contain the stapled app.
ditto -c -k --keepParent "$app" "$out/$name.zip"
ditto -c -k --keepParent build/dSYMs "$out/$name-dSYMs.zip"
# Creating an image directly from a folder can strip .DS_Store. Write the
# Finder layout on a private volume before compressing the entire disk.
dmg="$out/$name.dmg"
swift packaging/dmg/background.swift "$work/background.tiff"
mkdir "$volume"
if diskutil image create blank --help >/dev/null 2>&1; then
    diskutil image create blank --size 64M --volumeName browserer --format RAW "$work/disk.raw"
    diskutil image attach --nobrowse --mountPoint "$volume" "$work/disk.raw"
else
    hdiutil create -size 64m -volname browserer -fs APFS "$work/disk.dmg"
    hdiutil attach -nobrowse -mountpoint "$volume" "$work/disk.dmg"
fi
mounted=true
ditto "$app" "$volume/Browserer.app"
ln -s /Applications "$volume/Applications"
cp "$work/background.tiff" "$volume/.background.tiff"
cp packaging/dmg/FinderLayout "$volume/.DS_Store"
diskutil eject "$volume"
mounted=false
if [[ -f "$work/disk.raw" ]]; then
    diskutil image create from --format UDZO "$work/disk.raw" "$dmg"
else
    hdiutil convert "$work/disk.dmg" -format UDZO -o "$dmg"
fi
if "$signed"; then
    codesign --sign "$SIGN_IDENTITY" --keychain "$SIGN_KEYCHAIN" --timestamp "$dmg"
    notarize "$dmg" "$dmg"
    spctl -a -vv -t open --context context:primary-signature "$dmg"
else
    codesign --sign - "$dmg"
fi
codesign --verify --strict "$dmg"
(cd "$out" && shasum -a 256 "$name.dmg" "$name.zip" "$name-dSYMs.zip" > SHA256SUMS)

# The update feed. Release notes are the commit subjects since the previous release tag.
feed="$work/feed"
mkdir "$feed"
cp "$out/$name.zip" "$feed/"
previous="$(git describe --tags --abbrev=0 --match 'v[0-9]*' HEAD 2>/dev/null || true)"
git log --no-merges --format='- %s' ${previous:+"$previous..HEAD"} -n 40 > "$feed/$name.md" 2>/dev/null || true
if [[ ! -s "$feed/$name.md" ]]; then
    echo "- Bug fixes and improvements" > "$feed/$name.md"
fi
appcast_log="$(printf '%s' "$UPDATE_PRIVATE_KEY" | "$sparkle_bin/generate_appcast" --ed-key-file - \
    --download-url-prefix "https://github.com/$repository/releases/download/v$version/" \
    --full-release-notes-url "https://github.com/$repository/releases/tag/v$version" \
    --link "https://github.com/$repository" --embed-release-notes "$feed" 2>&1)"
echo "$appcast_log"
# generate_appcast only warns when the key does not match the app's SUPublicEDKey.
if grep -qi 'does not match' <<< "$appcast_log"; then
    echo "::error::The update signing key does not match SUPublicEDKey in the app" >&2
    exit 1
fi
printf '%s' "$UPDATE_PRIVATE_KEY" | "$sparkle_bin/sign_update" --verify "$feed/appcast.xml" --ed-key-file -
unset UPDATE_PRIVATE_KEY
for expected in "<sparkle:version>${version##*-}</sparkle:version>" \
                "<sparkle:bundleIdentifier>com.hesennivas.browserer</sparkle:bundleIdentifier>" \
                "url=\"https://github.com/$repository/releases/download/v$version/$name.zip\""; do
    if ! grep -qF "$expected" "$feed/appcast.xml"; then
        echo "::error::appcast.xml is missing $expected" >&2
        exit 1
    fi
done
cp "$feed/appcast.xml" "$out/appcast.xml"
scripts/render-cask.sh "$dmg" > "$out/browserer.rb"
ruby -c "$out/browserer.rb"
echo "Packaged $out"
