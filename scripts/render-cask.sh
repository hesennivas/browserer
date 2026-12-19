#!/usr/bin/env bash
# Render from the final, stapled image. Run from the repository root.
set -euo pipefail

image="${1:?Pass the path of a versioned Browserer DMG}"
if [[ ! "${image##*/}" =~ ^Browserer-([0-9]+\.[0-9]+\.[0-9]+-[0-9]{14})\.dmg$ ]]; then
    echo "Unexpected image filename: $image" >&2
    exit 1
fi
version="${BASH_REMATCH[1]}"
sha256="$(shasum -a 256 "$image" | awk '{print $1}')"
sed -e "s/@VERSION@/$version/g" -e "s/@SHA256@/$sha256/g" packaging/homebrew/browserer.rb.in
