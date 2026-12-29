# Shared by the scripts next to it, which start by loading it. Goes to the project folder.
set -euo pipefail
cd -P "$(dirname "${BASH_SOURCE[0]}")/.."

fail() { echo "$1 Nothing was changed." >&2; exit 1; }

# Makes the folder if needed. Refuses it when it is really somewhere else.
make_folder() {
    [ -L "$1" ] || mkdir -p "$1"
    [ "$(cd "$1" 2>/dev/null && pwd -P)" = "$1" ] || fail "“$1” points to another place."
}

# Moves something in a single step; see move.swift. `mv` would put it inside a folder that has the name already.
move() { swift scripts/move.swift "$@"; }

# Runs the calling script again while holding a lock, which the system lets go of however that ends.
# The lock is in the user's own temporary folder, the same one whatever TMPDIR says.
hold_lock() {
    [ "${MY_VIDEO_LOCKED:-}" != yes ] || return 0
    local status=0
    MY_VIDEO_LOCKED=yes lockf -ks -t 0 "$(getconf DARWIN_USER_TEMP_DIR)com.minhtu2501.video-editor.lock" "$PWD/scripts/$(basename "$0")" "$@" || status=$?
    [ "$status" != 75 ] || fail "Another build or installation is still running."
    exit "$status"
}
