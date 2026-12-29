#!/bin/sh
# Installs My Video for the current user, or replaces an earlier copy. To be pasted into Terminal:
#
#   (f=$(mktemp "${TMPDIR:-/tmp}/my-video.XXXXXX") && trap 'rm -f "$f"' EXIT && c=$(ulimit -f 200; curl -qfsS --max-time 60 -o "$f" -w '%{http_code}' https://raw.githubusercontent.com/minhtu2501/video-editor/main/install.sh) && [ "$c" = 200 ] && sh "$f")
#
# Downloads the latest release from GitHub, compares it with its checksum, and only then puts it in ~/Applications.
# Needs no password and no developer tools. An earlier copy stays until the new one is complete.
# That line runs nothing unless this script arrived whole. Should it be cut off all the same, it does nothing either,
# because everything starts on the last line.

id=com.minhtu2501.video-editor
releases=https://github.com/minhtu2501/video-editor/releases

fail() { echo "$1 Chưa có gì thay đổi." >&2; exit 1; }

is_ours() { [ ! -L "$1" ] && [ "$(plutil -extract CFBundleIdentifier raw "$1/Contents/Info.plist" 2>/dev/null)" = "$id" ]; }
is_there() { [ -e "$1" ] || [ -L "$1" ]; }
# Tells this very item from any other, whatever its name. Does not follow links.
identity() { stat -f %d:%i "$1" 2>/dev/null; }
is_version() { case "$1" in ''|.*|*.|*..*|*[!0-9.]*) return 1 ;; esac; }
# says <app> <key>: a version number from its Info.plist. An app that does not say a proper one counts as 0.
says() { said="$(plutil -extract "$2" raw "$1/Contents/Info.plist" 2>/dev/null)" && is_version "$said" && echo "$said" || echo 0; }
# newer <one> <other>: whether version one is higher.
newer() {
    awk -v one="$1" -v other="$2" 'BEGIN {
        n = split(one, a, "."); m = split(other, b, ".")
        for (i = 1; i <= n || i <= m; i++) if (a[i] + 0 != b[i] + 0) exit !(a[i] + 0 > b[i] + 0)
        exit 1 }'
}

# Gives something exactly the given name in one step: `new` only if the name is free, `swap` by exchanging the two.
move() {
    osascript -l JavaScript -e 'ObjC.bindFunction("renamex_np", ["int", ["char *", "char *", "unsigned int"]])
        function run(a) { if ($.renamex_np(a[1], a[2], a[0] === "swap" ? 2 : 4) !== 0) throw new Error("rename failed") }' "$@" >/dev/null 2>&1
}

# Keeps every other installation and update away from the folder that is open as number 9, or fails if one is under way.
lock() {
    osascript -l JavaScript -e 'ObjC.bindFunction("flock", ["int", ["int", "int"]])
        if ($.flock(9, 6) !== 0) throw new Error("locked")' >/dev/null 2>&1
}

# ask <address> <name of the file> <largest size>: fetches exactly this address, and says how GitHub answered and where it
# points to. `-q` keeps the user's own settings for curl out. Older versions of curl only refuse a file that admits to
# being too large, so the system stops all others: `ulimit` counts in blocks.
ask() {
    (ulimit -f "$(($3 / 512 + 1))"; exec curl -q --silent --proto '=https' --connect-timeout 20 --max-time 900 --max-filesize "$3" \
        --output "$work/$2" --write-out '%{http_code} %{redirect_url}' "$1") 2>/dev/null
}

# fetch <name> <largest size>: a file of the release `version`. GitHub keeps them in its storage and points there.
fetch() {
    answer="$(ask "$releases/download/v$version/$1" "$1" "$2")" || return 1
    case "$answer" in
        "302 https://release-assets.githubusercontent.com/"*|"302 https://objects.githubusercontent.com/"*) ;;
        *) return 1 ;;
    esac
    answer="$(ask "${answer#302 }" "$1" "$2")" || return 1
    [ "${answer%% *}" = 200 ] && [ "$(stat -f %z "$work/$1")" -le "$2" ]
}

# Whether a zip holds the app and nothing else: ordinary files and folders with plain names, each only once, and neither
# too many nor too large. `tar` unpacks what it lists here, never beyond the size it lists, and never through links.
# The app itself has the same rules, in AppUpdate.swift.
is_bounded() {
    (ulimit -f 2048; LC_ALL=C exec tar -tvf "$1") > "$1.list" 2>/dev/null || return 1
    LC_ALL=C awk '{
        name = $0; for (i = 1; i <= 8; i++) sub(/^ *[^ ]+/, "", name); sub(/^ /, "", name)
        path = name; isFolder = sub(/\/$/, "", path); size += $5
        if ($1 !~ /^[d-][r-][w-][x-][r-][w-][x-][r-][w-][x-]$/ || substr($1, 1, 1) != (isFolder ? "d" : "-") || $5 !~ /^[0-9]+$/ || path !~ /^My Video\.app(\/[A-Za-z0-9 _.+@~-]+)*$/ ||
            path ~ /\/\.\.?(\/|$)/ || path ~ /\/\._/ || seen[tolower(path)]++ || NR > 1000 || size > 500000000) { bad = 1; exit }
    } END { exit bad || !NR }' "$1.list"
}

finish() {
    # From the moment of the exchange, `new` may hold something that belongs to someone else. Only delete what is
    # certainly the app just downloaded, or the earlier copy once that app has taken its place.
    if [ -n "$new_identity" ] && is_there "$new"; then
        found="$(identity "$new")" || found=unknown
        if [ "$found" != "$new_identity" ] && ! { [ "$found" = "$old_identity" ] && [ "$(identity "$app")" = "$new_identity" ]; }; then
            echo "Thứ đang nằm trong “${stage}/new” không phải là bản vừa tải, nên được giữ nguyên ở đó." >&2
            stage=""
        fi
    fi
    rm -rf "$work" ${stage:+"$stage"}
    [ "$made_folder" != yes ] || rmdir "$folder" 2>/dev/null || true # only works while it is empty
}

main() {
    set -eu
    [ "$(uname -s)" = Darwin ] && [ "$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)" = 1 ] ||
        fail "Ứng dụng này chỉ chạy trên máy Mac dùng chip Apple (M1 trở lên)."
    system="$(sw_vers -productVersion)"
    [ "${system%%.*}" -ge 14 ] || fail "Ứng dụng này cần macOS 14 trở lên. Máy này đang dùng macOS ${system}."
    [ "$(id -u)" != 0 ] || fail "Hãy chạy lại lệnh này mà không dùng sudo."
    ! pgrep -xq VideoEditor || fail "Ứng dụng đang mở. Hãy đóng ứng dụng rồi chạy lại lệnh này."

    folder="$(cd ~ && pwd -P)/Applications"
    app="$folder/My Video.app"
    ! is_there "$folder" || [ "$(cd "$folder" 2>/dev/null && pwd -P)" = "$folder" ] || fail "“${folder}” đang trỏ tới một chỗ khác."
    ! is_there "$app" || is_ours "$app" || fail "“${app}” là một ứng dụng khác."

    stage=""
    new=""
    new_identity=""
    old_identity=""
    made_folder=""
    work="$(mktemp -d "${TMPDIR:-/tmp}/my-video.XXXXXX")"
    trap finish EXIT
    trap 'exit 1' HUP INT TERM

    echo "Đang tải ứng dụng…"
    # The latest release is the one GitHub points to. Both files come from that one.
    version="$(ask "$releases/latest" page 1000000)" || version=""
    case "$version" in "302 $releases/tag/v"*) version="${version#"302 $releases/tag/v"}" ;; *) version="" ;; esac
    { is_version "$version" && fetch My-Video.zip.sha256 1000 && fetch My-Video.zip 200000000; } ||
        fail "Chưa tải được ứng dụng. Hãy kiểm tra mạng rồi thử lại."
    [ "$(shasum -a 256 "$work/My-Video.zip" | cut -c1-64)" = "$(cut -c1-64 "$work/My-Video.zip.sha256")" ] ||
        fail "Tệp tải về bị lỗi. Hãy thử lại."
    is_bounded "$work/My-Video.zip" || fail "Tệp tải về không đúng ứng dụng này."

    # Only now is anything put next to other apps, so that taking the place of an earlier copy is a single step.
    is_there "$folder" || { mkdir "$folder"; made_folder=yes; }
    stage="$(mktemp -d "$folder/.my-video.XXXXXX")"
    new="${stage}/new/My Video.app"
    mkdir "$stage/new"
    tar -xf "$work/My-Video.zip" -C "$stage/new" --no-same-owner --no-same-permissions --no-acls --no-xattrs --no-fflags --no-mac-metadata 2>/dev/null || fail "Tệp tải về không đúng ứng dụng này."
    new_identity="$(identity "$new")"
    needed="$(says "$new" LSMinimumSystemVersion)"
    codesign --verify --strict "$new" 2>/dev/null && is_ours "$new" && [ "$(says "$new" CFBundleShortVersionString)" = "$version" ] ||
        fail "Tệp tải về không đúng ứng dụng này."
    [ "$needed" != 0 ] && ! newer "$needed" "$system" && file -b "$new/Contents/MacOS/VideoEditor" | grep -q arm64 ||
        fail "Bản mới nhất không chạy được trên máy này."

    # Only one installation at a time from here to the end of this script, when the system lets go of the lock. The app takes
    # the same one to update itself. Programs that know nothing of it are the reason for comparing identities as well.
    exec 9<"$folder"
    lock || fail "Ứng dụng đang được cài hoặc cập nhật ở một cửa sổ khác. Hãy đợi một phút rồi chạy lại lệnh này."
    ! pgrep -xq VideoEditor || fail "Ứng dụng đang mở. Hãy đóng ứng dụng rồi chạy lại lệnh này."
    if is_there "$app"; then
        # This very copy is the one that may be replaced. Whatever else turns up in its place is put back.
        old_identity="$(identity "$app")"
        is_ours "$app" || fail "“${app}” là một ứng dụng khác."
        ! newer "$(says "$app" CFBundleShortVersionString)" "$version" || fail "Máy này đã có bản mới hơn."
        [ "$(identity "$new")" = "$new_identity" ] && move swap "$new" "$app" || fail "Không thay được bản cũ."
        if [ "$(identity "$app")" != "$new_identity" ] || [ "$(identity "$new")" != "$old_identity" ] || ! is_ours "$new"; then
            # Unless the name has changed hands yet again.
            [ "$(identity "$app")" = "$new_identity" ] && move swap "$new" "$app" || exit 1
            [ "$(identity "$new")" = "$new_identity" ] || exit 1
            fail "Có thứ khác vừa lấy tên “${app}”."
        fi
    else
        [ "$(identity "$new")" = "$new_identity" ] && move new "$new" "$app" || fail "Không đặt được ứng dụng vào “${folder}”."
        if [ "$(identity "$app")" != "$new_identity" ]; then
            echo "“${app}” không phải là bản vừa tải. Đừng mở nó. Hãy xem đó là gì rồi chạy lại lệnh này." >&2
            exit 1
        fi
    fi
    echo "Đã cài xong. Hãy mở “My Video” (Video của tôi) từ Launchpad hoặc trong thư mục Ứng dụng của bạn."
}

main "$@"
