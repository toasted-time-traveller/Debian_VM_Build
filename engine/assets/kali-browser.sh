#!/bin/sh
# Container-wide URL router, exported to applications as $BROWSER.
# Covers helper scripts that call a browser indirectly (sensible-browser,
# python webbrowser, shell scripts honouring $BROWSER).  No eval, no shell
# interpolation of the URL; exactly one validated http(s) URL is accepted.
#   public website            -> host default browser (xdg-open via distrobox-host-exec)
#   localhost / private / IP  -> container Firefox, isolated persistent profile
#   anything else             -> refused with a message (never guessed)
# Applications with their own embedded browser never reach this script.
set -u
url=${1:-}
case "$url" in -*|'') echo 'kali-browser: expected one URL' >&2; exit 2 ;; esac
case "$url" in
    http://*|https://*) ;;
    *) echo "kali-browser: unsupported URL scheme (only http/https): refusing" >&2; exit 2 ;;
esac
case "$url" in *[!A-Za-z0-9._~:/?#@!\$\&\'\(\)*+,\;=%\[\]-]*) echo 'kali-browser: URL contains unsafe characters' >&2; exit 2 ;; esac
rest=${url#*://}
authority=${rest%%[/?#]*}
case "$authority" in *@*) echo 'kali-browser: URLs with credentials are refused' >&2; exit 2 ;; esac
host=${authority%%:*}
case "$authority" in \[*) host=${authority%%]*}; host=${host#[} ;; esac
public=no
case "$host" in
    ''|localhost|*.localhost|*.local|*.internal|*.test|*.lan|*.home.arpa|*.corp) ;;
    127.*|10.*|192.168.*|169.254.*|::1|fe80:*|fc*|fd*) ;;
    172.1[6-9].*|172.2[0-9].*|172.3[01].*) ;;
    *[!0-9.]*) case "$host" in *.*) public=yes ;; esac ;;
    *) ;;  # bare IPv4 literal
esac
if [ "$public" = yes ] && { command -v distrobox-host-exec >/dev/null 2>&1 || command -v xdg-open >/dev/null 2>&1; }; then
    if command -v distrobox-host-exec >/dev/null 2>&1; then exec distrobox-host-exec xdg-open "$url"; fi
    exec xdg-open "$url"
fi
fx=$(command -v firefox-esr || command -v firefox) || { echo 'kali-browser: no container Firefox installed' >&2; exit 127; }
profile=$HOME/.local/share/workstation-firefox-profile
umask 077
mkdir -p "$profile" 2>/dev/null
if [ ! -d "$profile" ] || [ ! -w "$profile" ] || [ "$(stat -c %u "$profile")" != "$(id -u)" ]; then
    echo "kali-browser: profile directory $profile is missing or not writable by $(id -un)" >&2
    exit 1
fi
exec "$fx" --no-remote --profile "$profile" "$url"
