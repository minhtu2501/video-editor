#!/bin/sh
# Installs My Video for the current user, or replaces an earlier copy:
#
#   curl -fsSL https://raw.githubusercontent.com/minhtu2501/video-editor/main/install.sh | sh
#
# Downloads the latest release from GitHub, compares it with its checksum, and only then puts it in ~/Applications.
# Needs no password and no developer tools. An earlier copy stays until the new one is complete.
# Nothing runs before the last line, so a download of this script that was cut off does nothing.

id=com.minhtu2501.video-editor
release=https://github.com/minhtu2501/video-editor/releases/latest/download

fail() { echo "$1 Chưa có gì thay đổi." >&2; exit 1; }

is_ours() { [ ! -L "$1" ] && [ "$(plutil -extract CFBundleIdentifier raw "$1/Contents/Info.plist" 2>/dev/null)" = "$id" ]; }
is_there() { [ -e "$1" ] || [ -L "$1" ]; }
# Tells this very item from any other, whatever its name. Does not follow links.
identity() { stat -f %d:%i "$1" 2>/dev/null; }

# Gives something exactly the given name in one step: `new` only if the name is free, `swap` by exchanging the two.
move() {
    osascript -l JavaScript -e 'ObjC.bindFunction("renamex_np", ["int", ["char *", "char *", "unsigned int"]])
        function run(a) { if ($.renamex_np(a[1], a[2], a[0] === "swap" ? 2 : 4) !== 0) throw new Error("rename failed") }' "$@" >/dev/null 2>&1
}

# fetch <name> <largest size>. Follows GitHub's redirects itself, so that nothing is ever asked of another place.
fetch() {
    url="$release/$1"
    for _ in 1 2 3 4 5; do
        case "$url" in
            https://github.com/*|https://release-assets.githubusercontent.com/*|https://objects.githubusercontent.com/*) ;;
            *) return 1 ;;
        esac
        answer="$(curl --silent --proto '=https' --connect-timeout 20 --max-time 900 --max-filesize "$2" \
            --output "$work/$1" --write-out '%{http_code} %{redirect_url}' "$url")" || return 1
        case "$answer" in
            200*) return 0 ;;
            30[1278]*) url="${answer#* }" ;;
            *) return 1 ;;
        esac
    done
    return 1
}

finish() {
    # From the moment of the exchange, `new` may hold something that belongs to someone else. Only delete what is
    # certainly the app just downloaded or the earlier copy it took the place of.
    if [ -n "$new_identity" ] && is_there "$new"; then
        found="$(identity "$new")" || found=unknown
        if [ "$found" != "$new_identity" ] && ! { [ "$found" = "$old_identity" ] && is_ours "$new"; }; then
            echo "Có thứ khác mang tên “${app}”. Nó vẫn còn nguyên trong “${work}/new”." >&2
            exit 1
        fi
    fi
    rm -rf "$work"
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
    [ -L "$folder" ] || mkdir -p "$folder"
    [ "$(cd "$folder" 2>/dev/null && pwd -P)" = "$folder" ] || fail "“${folder}” đang trỏ tới một chỗ khác."
    ! is_there "$app" || is_ours "$app" || fail "“${app}” là một ứng dụng khác."

    work="$(mktemp -d "$folder/.my-video.XXXXXX")"
    new="${work}/new/My Video.app"
    new_identity=""
    old_identity=""
    trap finish EXIT
    trap 'exit 1' HUP INT TERM

    echo "Đang tải ứng dụng…"
    { fetch My-Video.zip.sha256 1000 && fetch My-Video.zip 200000000; } ||
        fail "Chưa tải được ứng dụng. Hãy kiểm tra mạng rồi thử lại."
    [ "$(shasum -a 256 "$work/My-Video.zip" | cut -c1-64)" = "$(cut -c1-64 "$work/My-Video.zip.sha256")" ] ||
        fail "Tệp tải về bị lỗi. Hãy thử lại."

    ditto -x -k "$work/My-Video.zip" "$work/new" && codesign --verify --strict "$new" && is_ours "$new" ||
        fail "Tệp tải về không đúng ứng dụng này."

    new_identity="$(identity "$new")"
    if is_there "$app"; then
        old_identity="$(identity "$app")"
        is_ours "$app" || fail "“${app}” là một ứng dụng khác."
        move swap "$new" "$app" || fail "Không thay được bản cũ."
        if [ "$(identity "$new")" != "$old_identity" ] || ! is_ours "$new"; then
            # Something else took the name just before. Put it back, unless the name has changed hands yet again.
            [ "$(identity "$app")" = "$new_identity" ] && move swap "$new" "$app" || exit 1
            [ "$(identity "$new")" = "$new_identity" ] || exit 1
            fail "Có thứ khác vừa lấy tên “${app}”."
        fi
    else
        move new "$new" "$app" || fail "Không đặt được ứng dụng vào “${folder}”."
    fi
    echo "Đã cài xong. Hãy mở “My Video” (Video của tôi) từ Launchpad hoặc trong thư mục Ứng dụng của bạn."
}

main "$@"
