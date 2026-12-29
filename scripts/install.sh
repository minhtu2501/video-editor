#!/bin/bash
# Builds the app and puts it in the current user's Applications folder, replacing any earlier copy.
set -euo pipefail
cd "$(dirname "$0")/.."

if pgrep -xq VideoEditor; then
    echo "The app is open. Close it first, then run this again." >&2
    exit 1
fi
scripts/build-app.sh
mkdir -p ~/Applications
rm -rf ~/Applications/"My Video.app"
# Moved, not copied, so that Spotlight and Launchpad only ever show one.
mv "build/My Video.app" ~/Applications/
# Makes Launchpad and Spotlight notice it right away.
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f ~/Applications/"My Video.app"
echo "Installed. Open “My Video” from Launchpad, Spotlight or ~/Applications."
