#!/bin/bash
# Builds the app and packs it into one file to hand to a family member.
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/build-app.sh
rm -f "build/My Video.zip"
ditto -c -k --keepParent "build/My Video.app" "build/My Video.zip"
echo "Share this file: $PWD/build/My Video.zip"
