#!/bin/bash
# Builds the app and puts it in the current user's Applications folder, replacing any earlier copy.
source "$(dirname "$0")/common.sh"

[ $# = 0 ] || fail "This always installs into your Applications folder."
pgrep -xq VideoEditor && fail "The app is open. Close it first, then run this again."
scripts/build-app.sh --install
echo "Installed in ~/Applications. Launchpad and Spotlight may need a moment to show it."
