#!/usr/bin/env bash
# A release supplies BUILD_NUMBER so every step uses the same UTC second.
set -euo pipefail

base="$(cat "$(dirname "$0")/../VERSION")"
build="${BUILD_NUMBER:-$(date -u +%Y%m%d%H%M%S)}"
if [[ ! "$base" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "VERSION must contain three dot-separated numbers" >&2
    exit 1
fi
if [[ ! "$build" =~ ^[0-9]{14}$ ]]; then
    echo "BUILD_NUMBER must contain 14 UTC timestamp digits" >&2
    exit 1
fi
echo "$base-$build"
