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
# Back up before any account mutation, even when the old status is P.
root sh -c 'umask 077; d=$(mktemp -d /root/workstation-auth-backup.XXXXXXXX); cp -a /etc/passwd /etc/shadow "$d/"; chmod 700 "$d"; printf "Account backup: %s\n" "$d"'
field=$(root awk -F: -v u="$user" '$1==u {print $2}' /etc/passwd)
if [[ $field != x ]]; then
  echo 'Repairing inconsistent container passwd/shadow records using pwconv.'
  root pwconv
fi
[[ $(root awk -F: -v u="$user" '$1==u {print $2}' /etc/passwd) == x ]] || { echo 'Account conversion did not produce a shadow-linked account.'; exit 1; }
# Always provision a known credential in an explicit repair run. Do not assume
# a P status means the user knows the current password. Never echo or log it.
root sh -c 'command -v openssl >/dev/null && command -v chpasswd >/dev/null' || { echo 'Container openssl or chpasswd unavailable; no password changed.'; exit 1; }
echo 'Choose a new password for the Kali container only. Your Debian password is unchanged.'
set +x
IFS= read -r -s -p 'New Kali password: ' secret; echo
IFS= read -r -s -p 'Repeat Kali password: ' repeat; echo
if [[ -z $secret || $secret != "$repeat" ]]; then
  unset secret repeat; echo 'Passwords empty or do not match; no password changed.'; exit 1
fi
unset repeat
# Pass the secret only over stdin; the helper itself is supplied as a command
# string from this trusted project, not from application metadata.
if ! printf '%s\n' "$secret" | podman exec -i --user 0 "$box" /bin/sh -c "$(cat "$ENGINE_DIR/assets/kali-set-password.sh")" workstation-password "$user"; then
  unset secret; echo 'Container password update failed.'; exit 1
fi
unset secret
[[ $(root passwd -S "$user" | awk '{print $2}') == P ]] || { echo 'Container password is not usable; authorization repair failed.'; exit 1; }
echo 'New container password stored and verified. Enter that new password at the next prompt.'
# Start a fresh authentication transaction. Do not modify PAM or Polkit policy.
if ! distrobox enter --name "$box" -- pkexec /usr/bin/id -u; then
  echo 'Polkit rejected the verified new credential or could not complete authentication.' >&2
  echo 'Recent container Polkit messages:' >&2
  root journalctl -b -u polkit --no-pager -n 12 >&2 || true
  echo 'Authorization repair not verified; existing launchers retained.' >&2
  exit 1
fi
bash "$ENGINE_DIR/refresh-kali-menu.sh"
echo 'Authorization test passed; launchers refreshed. Privileged GUI tools can request terminal authentication if needed.'
