#!/bin/sh
# Select Polkit's authentication-helper arrangement INSIDE the Kali container.
# Run as container root.  Usage: kali-helper-mode.sh show|setuid|socket|rollback
#
# polkit >= 127 can authenticate through a socket-activated, non-setuid helper
# (polkit-agent-helper.socket).  Upstream regressions affect that path
# (polkit issues #686 and #695), and Kali's preset leaves the socket disabled
# while Debian/Kali packaging dropped the helper's setuid bit (Kali #9497).
#   setuid : upstream's long-standing (<= 126) arrangement: setuid-root helper,
#            socket masked.  Recorded with dpkg-statoverride so upgrades keep it.
#   socket : socket helper enabled, no setuid bit.
# Every change is recorded for rollback in $STATE.
set -eu
HELPER=${WSM_HELPER:-/usr/lib/polkit-1/polkit-agent-helper-1}  # WSM_* overrides exist for tests only
[ -e "$HELPER" ] || HELPER=/usr/libexec/polkit-agent-helper-1
SOCK=polkit-agent-helper.socket
STATE=${WSM_STATE:-/var/lib/workstation-kali-auth}
mode=${1:-show}
umask 077

current() {
    perm=$(stat -c %a "$HELPER" 2>/dev/null || echo missing)
    enabled=$(systemctl is-enabled "$SOCK" 2>/dev/null || true)
    active=$(systemctl is-active "$SOCK" 2>/dev/null || true)
    sockfile=no; [ -S /run/polkit/agent-helper.socket ] && sockfile=yes
    ovr=no; dpkg-statoverride --list "$HELPER" >/dev/null 2>&1 && ovr=yes
    case "$perm:$active" in
        4*:inactive|4*:failed|4*:unknown|4*:) m=setuid ;;
        *:active) m=socket ;;
        4*:*) m=setuid ;;
        *) m=none ;;
    esac
    printf 'HELPER_PATH=%s\nHELPER_PERM=%s\nHELPER_STATEOVERRIDE=%s\nSOCKET_ENABLED=%s\nSOCKET_ACTIVE=%s\nSOCKET_FILE=%s\nHELPER_MODE=%s\n' \
        "$HELPER" "$perm" "$ovr" "${enabled:-unknown}" "${active:-unknown}" "$sockfile" "$m"
}

save_once() {
    mkdir -p "$STATE"; chmod 700 "$STATE"
    [ -e "$STATE/helper.before" ] && return 0
    {
        printf 'perm=%s\n' "$(stat -c %a "$HELPER")"
        printf 'owner=%s\n' "$(stat -c %U:%G "$HELPER")"
        printf 'statoverride=%s\n' "$(dpkg-statoverride --list "$HELPER" 2>/dev/null | tr ' ' ':' || true)"
        printf 'enabled=%s\n' "$(systemctl is-enabled "$SOCK" 2>/dev/null || echo unknown)"
        printf 'active=%s\n' "$(systemctl is-active "$SOCK" 2>/dev/null || echo unknown)"
    } > "$STATE/helper.before"
}

case "$mode" in
show) current ;;
setuid)
    [ -e "$HELPER" ] || { echo 'polkit-agent-helper-1 not found' >&2; exit 1; }
    save_once
    systemctl stop "$SOCK" 2>/dev/null || true
    systemctl disable "$SOCK" 2>/dev/null || true
    systemctl mask "$SOCK" >/dev/null 2>&1 || { echo 'could not mask socket' >&2; exit 1; }
    [ -n "${WSM_HELPER:-}" ] || chown root:root "$HELPER"
    if dpkg-statoverride --list "$HELPER" >/dev/null 2>&1; then
        dpkg-statoverride --remove "$HELPER"
    fi
    dpkg-statoverride --update --add root root 4755 "$HELPER"
    chmod 4755 "$HELPER"
    systemctl daemon-reload
    systemctl restart polkit.service
    current ;;
socket)
    [ -e "$HELPER" ] || { echo 'polkit-agent-helper-1 not found' >&2; exit 1; }
    save_once
    systemctl unmask "$SOCK" 2>/dev/null || true
    systemctl daemon-reload
    systemctl enable "$SOCK" >/dev/null 2>&1 || ln -sf /usr/lib/systemd/system/$SOCK /etc/systemd/system/sockets.target.wants/$SOCK
    systemctl start "$SOCK"
    systemctl restart polkit.service
    current ;;
rollback)
    [ -r "$STATE/helper.before" ] || { echo 'No recorded helper state; nothing to roll back.'; exit 0; }
    # shellcheck disable=SC1090
    . "$STATE/helper.before"
    systemctl stop "$SOCK" 2>/dev/null || true
    systemctl unmask "$SOCK" 2>/dev/null || true
    if dpkg-statoverride --list "$HELPER" >/dev/null 2>&1; then dpkg-statoverride --remove "$HELPER"; fi
    case "$statoverride" in
        ?*) o=$(printf '%s' "$statoverride" | cut -d: -f1); g=$(printf '%s' "$statoverride" | cut -d: -f2); m=$(printf '%s' "$statoverride" | cut -d: -f3)
            dpkg-statoverride --update --add "$o" "$g" "$m" "$HELPER" ;;
    esac
    chmod "$perm" "$HELPER"; [ -n "${WSM_HELPER:-}" ] || chown "$owner" "$HELPER"
    case "$enabled" in enabled) systemctl enable "$SOCK" >/dev/null 2>&1 || true ;; masked) systemctl mask "$SOCK" >/dev/null 2>&1 || true ;; esac
    [ "$active" = active ] && systemctl start "$SOCK" || true
    systemctl daemon-reload
    systemctl restart polkit.service
    rm -f "$STATE/helper.before"
    current ;;
*) echo 'usage: kali-helper-mode.sh show|setuid|socket|rollback' >&2; exit 2 ;;
esac
