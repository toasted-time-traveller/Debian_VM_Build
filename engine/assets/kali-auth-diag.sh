#!/bin/sh
# One consolidated, non-destructive, secret-free collector for the Kali
# container's authorization stack.  Run as container root.  Output is filtered
# so that password hashes and key=value secrets are never printed.
# It never reads password fields: account structure comes from
# kali-account-state.py, which reports only the CLASS of each field.
set -u
D=$(dirname "$0")
USER_NAME=${1:-}
section() { printf '\n## %s\n' "$1"; }
redact() { sed -E 's/\$[0-9a-z]{1,2}\$[^[:space:]:]+/<hash-redacted>/g; s/((pass(word|wd)?|token|secret|key)=)[^[:space:]]+/\1<redacted>/Ig'; }
{
section VERSIONS
for p in polkitd pkexec libpolkit-agent-1-0 libpam-modules libpam-systemd systemd dbus policykit-1-gnome kali-linux-default; do
    printf '%s=%s\n' "$p" "$(dpkg-query -W -f='${Version}' "$p" 2>/dev/null || echo not-installed)"
done
printf 'kernel=%s\n' "$(uname -r)"
printf 'pid1=%s\n' "$(cat /proc/1/comm 2>/dev/null)"
grep -E '^(PRETTY_NAME|VERSION_ID)=' /etc/os-release 2>/dev/null

section PROCESS_RESTRICTIONS
grep -E '^(NoNewPrivs|Seccomp|CapBnd|CapEff):' /proc/self/status
printf 'pid1 '; grep -E '^NoNewPrivs:' /proc/1/status
echo 'uid_map:'; cat /proc/self/uid_map
echo 'gid_map:'; cat /proc/self/gid_map

section MOUNTS
for f in /etc/passwd /etc/shadow /etc/group /etc/pam.d /usr/lib/pam.d /run/polkit /run; do
    printf '%s -> ' "$f"; findmnt -n -o TARGET,FSTYPE -T "$f" 2>/dev/null | head -1 || echo unknown
done

section ACCOUNT_STRUCTURE
if [ -n "$USER_NAME" ] && [ -x "$D/kali-account-state.py" ]; then
    python3 "$D/kali-account-state.py" inspect --user "$USER_NAME" 2>&1
else
    echo 'not requested'
fi
echo 'nsswitch:'; grep -E '^(passwd|shadow|group):' /etc/nsswitch.conf

section PAM_POLKIT_STACK
for f in /etc/pam.d/polkit-1 /usr/lib/pam.d/polkit-1; do
    if [ -r "$f" ]; then echo "# effective file: $f"; grep -Ev '^[[:space:]]*(#|$)' "$f"; break; fi
done
for f in common-auth common-account; do
    p=/etc/pam.d/$f; [ -r "$p" ] || p=/usr/lib/pam.d/$f
    [ -r "$p" ] && { echo "# $p"; grep -Ev '^[[:space:]]*(#|$)' "$p"; }
done

section POLKIT_HELPER
H=/usr/lib/polkit-1/polkit-agent-helper-1; [ -e "$H" ] || H=/usr/libexec/polkit-agent-helper-1
ls -l "$H" /usr/bin/pkexec 2>&1
dpkg-statoverride --list '*polkit*' 2>/dev/null || echo 'no polkit statoverride'
sh "$D/kali-helper-mode.sh" show 2>&1
for u in polkit-agent-helper.socket polkit.service dbus.service systemd-logind.service; do
    printf '%s enabled=%s active=%s\n' "$u" "$(systemctl is-enabled "$u" 2>/dev/null)" "$(systemctl is-active "$u" 2>/dev/null)"
done
systemctl --failed --no-legend --no-pager 2>/dev/null | head -20
busctl --system status org.freedesktop.PolicyKit1 >/dev/null 2>&1 && echo 'PolicyKit1 on system bus: yes' || echo 'PolicyKit1 on system bus: NO'

section SESSIONS
loginctl list-sessions --no-legend --no-pager 2>&1 | head -20
for s in $(loginctl list-sessions --no-legend --no-pager 2>/dev/null | awk '{print $1}' | head -10); do
    loginctl show-session "$s" -p Id -p Class -p Type -p State -p Active -p TTY -p Leader 2>/dev/null | tr '\n' ' '; echo
done

section GRAPHICAL_AGENT_CANDIDATES
for a in /usr/lib/policykit-1-gnome/polkit-gnome-authentication-agent-1 /usr/libexec/polkit-gnome-authentication-agent-1 \
         /usr/lib/mate-polkit/polkit-mate-authentication-agent-1 /usr/bin/lxqt-policykit-agent /usr/lib/x86_64-linux-gnu/libexec/polkit-kde-authentication-agent-1; do
    [ -x "$a" ] && echo "present: $a"
done

section POLKIT_JOURNAL
journalctl -b --no-pager -n 60 -u polkit.service 2>&1 | tail -60
journalctl -b --no-pager -n 40 -t polkit-agent-helper-1 -t pkexec 2>&1 | tail -40
journalctl -b --no-pager -n 40 -u 'polkit-agent-helper@*' 2>&1 | tail -40

section FACTS
sh "$D/kali-helper-mode.sh" show 2>/dev/null | sed 's/^/FACT_/'
printf 'FACT_POLKIT_VERSION=%s\n' "$(dpkg-query -W -f='${Version}' polkitd 2>/dev/null || echo none)"
printf 'FACT_NONEWPRIVS=%s\n' "$(awk '/^NoNewPrivs:/{print $2}' /proc/self/status)"
printf 'FACT_PID1=%s\n' "$(cat /proc/1/comm 2>/dev/null)"
printf 'FACT_SESSION_COUNT=%s\n' "$(loginctl list-sessions --no-legend --no-pager 2>/dev/null | wc -l)"
} 2>&1 | redact
