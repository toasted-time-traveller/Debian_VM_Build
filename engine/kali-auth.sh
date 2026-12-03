#!/usr/bin/env bash
# Repair the selected rootless container only. Never change host account files.
set -Eeuo pipefail
[[ $EUID != 0 && -t 0 && -t 1 ]] || { echo 'Run as your normal user in an interactive terminal.' >&2; exit 1; }
ENGINE_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
source "$ENGINE_DIR/kali-selection.sh"
box=$(kali_active_box)
user=$(id -un)
[[ $user =~ ^[a-z_][a-z0-9_-]*$ ]] || exit 2
podman container exists "$box" || { echo 'Kali container not found.'; exit 1; }
[[ $(podman info --format '{{.Host.Security.Rootless}}') == true ]] || { echo 'Rootless Podman required.'; exit 1; }
distrobox enter --name "$box" -- true
root() { podman exec --user 0 "$box" "$@"; }
root sh -c 'test "$(cat /proc/1/comm)" = systemd && systemctl start dbus.service polkit.service && busctl --system status org.freedesktop.PolicyKit1 >/dev/null'
# Use the account database tooling rather than rewriting shadow by hand.
# pwconv repairs the passwd/shadow link; backups remain root-only in Kali.
field=$(root awk -F: -v u="$user" '$1==u {print $2}' /etc/passwd)
if [[ $field != x ]]; then
  echo 'Repairing inconsistent container passwd/shadow records using pwconv.'
  root sh -c 'umask 077; d=$(mktemp -d /root/workstation-auth-backup.XXXXXXXX); cp -a /etc/passwd /etc/shadow "$d/"; chmod 700 "$d"; printf "Account backup: %s\n" "$d"; pwconv'
fi
[[ $(root awk -F: -v u="$user" '$1==u {print $2}' /etc/passwd) == x ]] || { echo 'Account conversion did not produce a shadow-linked account.'; exit 1; }
status=$(root passwd -S "$user" | awk '{print $2}')
if [[ $status != P ]]; then
  echo 'Set a password for the Kali container account (not your Debian host).'
  podman exec -it --user 0 "$box" passwd "$user"
fi
[[ $(root passwd -S "$user" | awk '{print $2}') == P ]] || { echo 'Container password is not usable; authorization repair failed.'; exit 1; }
root awk -F: -v u="$user" '$1==u && length($2)>0 && $2 !~ /^[!*]/ {ok=1} END {exit !ok}' /etc/shadow
# Require actual authentication, not just presence of services.
echo 'Testing container Polkit authorization. Enter the Kali password if asked.'
distrobox enter --name "$box" -- pkexec /usr/bin/id -u || { echo 'Polkit authorization test failed.'; exit 1; }
bash "$ENGINE_DIR/refresh-kali-menu.sh"
echo 'Authorization test passed; launchers refreshed. Privileged GUI tools can request terminal authentication if needed.'
