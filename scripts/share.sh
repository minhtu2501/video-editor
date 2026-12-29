#!/bin/bash
# Builds the app and packs it into "My Video.zip" in the given folder, `build` unless told otherwise.
# An earlier zip stays until the new one is complete.
set -euo pipefail
cd "$(dirname "$0")/.."

folder="${1:-build}"
[ ! -L "$folder" ] || { echo "“$folder” points to another place. Nothing was changed." >&2; exit 1; }
mkdir -p "$folder"
work="$(mktemp -d "$folder/.my-video.XXXXXX")"
trap 'rm -rf "$work"' EXIT

scripts/build-app.sh "$work"
ditto -c -k --keepParent "$work/My Video.app" "$work/new.zip"
ditto -x -k "$work/new.zip" "$work/unpacked"
codesign --verify --strict "$work/unpacked/My Video.app"
mv -f "$work/new.zip" "$folder/My Video.zip"
echo "Packed $folder/My Video.zip"
