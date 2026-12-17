#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# hyprdesk installer. Works in place: the clone stays where it is.
#
#   ./install.sh               check dependencies, build the media hosts, link the `hyprdesk`
#                              command, hook the plugin into hyprland.lua (asks first)
#   ./install.sh --deps        also install missing packages with pacman (sudo); the
#                              optional ones only if you say so
#   ./install.sh --yes         do not ask
#   ./install.sh --uninstall   unhook, stop the elements, remove the command
#
# The lines added to hyprland.lua sit between "-- >>> hyprdesk >>>" and "-- <<< hyprdesk <<<".

set -eu

root=$(cd "$(dirname "$0")" && pwd -P)
conf=${XDG_CONFIG_HOME:-$HOME/.config}/hypr/hyprland.lua
bindir=$HOME/.local/bin
begin='-- >>> hyprdesk >>>'
end='-- <<< hyprdesk <<<'

deps=no yes=no uninstall=no
for a in "$@"; do
    case $a in
        --deps) deps=yes ;;
        --yes | -y) yes=yes ;;
        --uninstall) uninstall=yes ;;
        -h | --help) sed -n '3,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "install.sh: unknown option $a" >&2; exit 2 ;;
    esac
done

if [ -t 1 ]; then
    B=$(printf '\033[1m') G=$(printf '\033[32m') Y=$(printf '\033[33m') R=$(printf '\033[31m') N=$(printf '\033[0m')
else
    B= G= Y= R= N=
fi
step() { printf '%s==>%s %s\n' "$B" "$N" "$*"; }
ok() { printf '  %s✓%s %s\n' "$G" "$N" "$*"; }
warn() { printf '  %s!%s %s\n' "$Y" "$N" "$*"; }
die() { printf '%serror:%s %s\n' "$R" "$N" "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

ask() { # question → 0 for yes
    [ "$yes" = yes ] && return 0
    [ -t 0 ] || return 1
    printf '  %s [y/N] ' "$1"
    read -r reply || return 1
    case $reply in y | Y | yes | д | Д | да) return 0 ;; *) return 1 ;; esac
}

version_ge() { # have want
    [ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -n1)" = "$2" ]
}

# --- uninstall ------------------------------------------------------------------------------

if [ "$uninstall" = yes ]; then
    step "Removing hyprdesk"
    if [ -f "$conf" ] && grep -qF -- "$begin" "$conf"; then
        if ask "Remove the hyprdesk lines from $conf?"; then
            tmp=$(mktemp)
            # the block and the blank line the installer put before it
            awk -v b="$begin" -v e="$end" '
                $0 == b { skip = 1; held = 0; next }
                skip { if ($0 == e) skip = 0; next }
                held { print ""; held = 0 }
                $0 == "" { held = 1; next }
                { print }
                END { if (held) print "" }' "$conf" >"$tmp"
            cat "$tmp" >"$conf" # keep the file (and its owner, mode, symlink)
            rm -f "$tmp"
            ok "unhooked from $conf"
        fi
    elif [ -f "$conf" ] && grep -q hyprdesk "$conf"; then
        warn "$conf loads hyprdesk without the installer's markers: remove those lines by hand"
    fi
    if have hyprctl && hyprctl version >/dev/null 2>&1; then
        hyprctl reload config-only >/dev/null 2>&1 || true
        sleep 1
        # the config no longer runs hyprdesk: nobody would stop its elements
        if [ "$(hyprctl repl 'return package.loaded.hyprdesk and "yes" or "no"' 2>/dev/null)" != yes ]; then
            "$root/bin/hyprdesk" kill-all >/dev/null 2>&1 || true
            ok "elements stopped"
        fi
    fi
    if [ -L "$bindir/hyprdesk" ] && [ "$(readlink -f "$bindir/hyprdesk")" = "$root/bin/hyprdesk" ]; then
        rm -f "$bindir/hyprdesk"
        ok "removed $bindir/hyprdesk"
    fi
    echo "  Prepared videos stay in ~/.cache/hyprdesk; the clone is $root."
    exit 0
fi

# --- dependencies ---------------------------------------------------------------------------

step "Checking dependencies"
missing= missing_pkgs= optional_pkgs= aur=

need() { # what package found? [note]
    if [ "$3" = yes ]; then
        ok "$1"
    else
        printf '  %s✗%s %s%s\n' "$R" "$N" "$1" "${4:+ — $4}"
        missing="$missing $1"
        missing_pkgs="$missing_pkgs $2"
    fi
}

optional() { # command package what-for [aur]
    if have "$1"; then
        ok "$1 ($3)"
    else
        printf '  %s–%s %s: %s\n' "$Y" "$N" "$1" "$3"
        if [ "${4-}" = aur ]; then aur="$aur $2"; else optional_pkgs="$optional_pkgs $2"; fi
    fi
}

hv=
if have hyprctl; then hv=$(hyprctl version 2>/dev/null | awk 'NR == 1 { print $2 }'); fi
if [ -z "$hv" ] && have Hyprland; then hv=$(Hyprland --version 2>/dev/null | awk 'NR == 1 { print $2 }'); fi
if [ -n "$hv" ] && version_ge "$hv" 0.57; then f=yes; else f=no; fi
need "Hyprland ≥ 0.57${hv:+ ($hv)}" hyprland "$f" "the Lua config arrived in 0.57"

kv=
if have kitty; then kv=$(kitty --version | awk '{ print $2 }'); fi
if [ -n "$kv" ] && version_ge "$kv" 0.51; then f=yes; else f=no; fi
need "kitty ≥ 0.51${kv:+ ($kv)}" kitty "$f" "kitten panel draws terminal elements"

for c in mpv:mpv meson:meson ninja:ninja cc:gcc pkg-config:pkgconf wayland-scanner:wayland; do
    if have "${c%%:*}"; then f=yes; else f=no; fi
    need "${c%%:*}" "${c#*:}" "$f"
done
if have pkg-config; then
    for m in 'mpv >= 2.1:mpv' 'wayland-client:wayland' 'wayland-egl:wayland' 'egl:mesa' 'wayland-protocols >= 1.32:wayland-protocols'; do
        if pkg-config --exists "${m%%:*}"; then f=yes; else f=no; fi
        need "${m%%:*}" "${m#*:}" "$f" "a library to build hyprdesk-media"
    done
fi

optional chafa chafa "ascii elements"
optional magick imagemagick "image elements"
optional ffmpeg ffmpeg "hyprdesk prepare"
optional yt-dlp yt-dlp "videos by link"
optional awww awww "picture wallpapers"
optional python3 python "the showcase, mpvpaper"
optional cmatrix cmatrix "preset.cmatrix"
optional cava cava "preset.cava"
optional btop btop "preset.btop"
optional cbonsai cbonsai "preset.cbonsai" aur
optional wallust wallust 'palette = "wallust"' aur

pkgs=$(printf '%s\n' $missing_pkgs | awk 'NF && !seen[$0]++' | tr '\n' ' ')
if [ -n "$pkgs" ] || [ -n "$optional_pkgs" ]; then
    echo
    if have pacman; then
        [ -n "$pkgs" ] && echo "  needed:   sudo pacman -S --needed $pkgs"
        [ -n "$optional_pkgs" ] && echo "  optional: sudo pacman -S --needed$optional_pkgs"
        [ -n "$aur" ] && echo "  AUR:     $aur"
        if [ "$deps" = yes ] && [ -z "${HYPRDESK_DEPS_DONE-}" ]; then
            want=$pkgs
            if [ -n "$optional_pkgs" ] && ask "Also install the optional ones?"; then
                want="$want$optional_pkgs"
            fi
            if [ -n "$want" ]; then
                # shellcheck disable=SC2086
                sudo pacman -S --needed $want
                HYPRDESK_DEPS_DONE=1 exec "$0" "$@" # check again, once
            fi
        fi
    else
        echo "  install with your package manager:$missing_pkgs$optional_pkgs$aur"
    fi
fi
[ -z "$missing" ] || die "missing:$missing (./install.sh --deps installs them with pacman)"

# --- build ----------------------------------------------------------------------------------

step "Building hyprdesk-media and hyprdesk-card"
if [ ! -f "$root/media/build/build.ninja" ]; then
    meson setup "$root/media/build" "$root/media" >/dev/null || die "meson setup failed (see media/build/meson-logs)"
fi
meson compile -C "$root/media/build" >/dev/null || die "the build failed: meson compile -C media/build"
ok "media/build/hyprdesk-media, media/build/hyprdesk-card"

# --- the command ----------------------------------------------------------------------------

step "Linking the hyprdesk command"
mkdir -p "$bindir"
if [ -e "$bindir/hyprdesk" ] && [ ! -L "$bindir/hyprdesk" ]; then
    warn "$bindir/hyprdesk exists and is not a link: left as it is"
else
    ln -sfn "$root/bin/hyprdesk" "$bindir/hyprdesk"
    ok "$bindir/hyprdesk → $root/bin/hyprdesk"
fi
case :$PATH: in
    *":$bindir:"*) ;;
    *) warn "$bindir is not in PATH" ;;
esac

# --- hyprland.lua ---------------------------------------------------------------------------

step "Hooking into hyprland.lua"
# something to see right away, from what is installed
if have cbonsai; then
    example='bonsai = desk.term({ cmd = desk.preset.cbonsai(), box = desk.region.right({ padding = "10%" }) }),'
elif have cmatrix; then
    example='matrix = desk.term({ cmd = desk.preset.cmatrix(), box = desk.region.right({ padding = "10%" }) }),'
else
    example='-- clock = desk.term({ cmd = { "tty-clock", "-c" }, box = desk.region.right({ padding = "10%" }) }),'
fi
block="$begin
-- hyprdesk: a live desktop. Examples: $root/examples, every field: $root/SPEC.md
local hyprdesk_lua = \"$root/lua\"
package.path = hyprdesk_lua .. \"/?.lua;\" .. hyprdesk_lua .. \"/?/init.lua;\" .. package.path
local desk = require(\"hyprdesk\")
desk.setup({
    elements = {
        $example
    },
    rules = {
        { when = \"windows_present\", pause = \"all\" }, -- windows on the workspace: everything freezes
    },
})
hl.bind(\"SUPER + ALT + P\", function() desk.toggle(\"all\") end)
$end"

if [ -f "$conf" ] && grep -q hyprdesk "$conf"; then
    ok "$conf already loads hyprdesk"
elif [ -f "$conf" ] && ask "Add hyprdesk to the end of $conf?"; then
    printf '\n%s\n' "$block" >>"$conf"
    ok "added; Hyprland reloads the config by itself"
else
    [ -f "$conf" ] || warn "no $conf (Hyprland 0.57+ reads its config from hyprland.lua)"
    echo "  Add this to hyprland.lua:"
    echo
    printf '%s\n' "$block" | sed 's/^/    /'
fi

echo
step "${G}Done.${N} Try: hyprdesk status · examples/showcase/run start · ./install.sh --uninstall"
