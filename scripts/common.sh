# Shared by the scripts next to it, which start by loading it. Goes to the project folder.
set -euo pipefail
cd -P "$(dirname "${BASH_SOURCE[0]}")/.."

fail() { echo "$1 Nothing was changed." >&2; exit 1; }

# Makes the folder if needed. Refuses it when it is really somewhere else.
make_folder() {
    [ -L "$1" ] || mkdir -p "$1"
    [ "$(cd "$1" 2>/dev/null && pwd -P)" = "$1" ] || fail "“$1” points to another place."
}

# Gives something exactly this name. `mv` would put it inside a folder that has the name already.
rename_to() { perl -e 'rename $ARGV[0], $ARGV[1] or die "Could not make $ARGV[1]: $!\n"' "$1" "$2"; }
