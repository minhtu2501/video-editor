#!/bin/bash
# Builds the app and puts it in the current user's Applications folder, replacing any earlier copy.
set -euo pipefail
cd "$(dirname "$0")/.."

if pgrep -xq VideoEditor; then
    echo "The app is open. Close it first, then run this again." >&2
    exit 1
fi
scripts/build-app.sh ~/Applications
echo "Installed in ~/Applications. Launchpad and Spotlight may need a moment to show it."
