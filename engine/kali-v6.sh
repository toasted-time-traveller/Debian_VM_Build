#!/usr/bin/env bash
set -Eeuo pipefail
[[ $EUID != 0 ]] || { echo 'Run as ordinary user'; exit 1; }
ENGINE_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
source "$ENGINE_DIR/kali-container.sh"
state="$HOME/.local/share/debian-workstation"
candidate=workstation-kali-v6
for c in podman distrobox; do command -v "$c" >/dev/null || { echo "Missing $c"; exit 1; }; done
probe() {
  podman container exists "$1" || return 1
  distrobox enter --no-tty --name "$1" -- /bin/sh -c '
    printf "PID 1: "; cat /proc/1/comm
    [ "$(cat /proc/1/comm)" = systemd ] || exit 1
    systemctl is-active dbus.service || exit 1
    systemctl is-active polkit.service || exit 1
    busctl --system status org.freedesktop.PolicyKit1 >/dev/null || exit 1
    dpkg-query -W "-f=\${Status}" kali-linux-default | grep -qx "install ok installed"
  '
}
select_box() {
  local old tmp
  old=$(kali_active_box)
  mkdir -p "$state"
  tmp=$(mktemp "$state/.active.XXXXXX")
  printf '%s\n' "$1" > "$tmp"; mv -f "$tmp" "$state/active-kali-box"
  if ! bash "$ENGINE_DIR/refresh-kali-menu.sh"; then
    printf '%s\n' "$old" > "$state/active-kali-box"
    bash "$ENGINE_DIR/refresh-kali-menu.sh" || echo 'Menu rollback failed; rerun refresh.' >&2
    return 1
  fi
}
case ${1:-} in
 prepare)
   KALI_BOX_NAME=$candidate
   if ! podman container exists "$candidate"; then
     free=$(df -Pk "$HOME" | awk 'NR==2 {print $4}')
     ((free >= 18874368)) || { echo 'At least 18 GiB free required for side-by-side installation.'; exit 1; }
     mkdir -p "$state/kali-home-v6"
     distrobox create --name "$candidate" --image "$KALI_BOX_IMAGE" --home "$state/kali-home-v6" --init --additional-packages 'systemd libpam-systemd dbus polkitd pkexec' --yes
   fi
   kali_apt update || kali_apt_ipv4 update
   kali_apt install -y kali-linux-default kali-menu python3 libglib2.0-bin systemd libpam-systemd dbus polkitd pkexec || { kali_apt_ipv4 update; kali_apt_ipv4 install -y kali-linux-default kali-menu python3 libglib2.0-bin systemd libpam-systemd dbus polkitd pkexec; }
   in_kali sudo -n systemctl start dbus.service polkit.service
   probe "$candidate"
   echo 'Candidate service checks passed. Existing box and home retained. Use --activate-kali-v6 to switch after testing.'
   ;;
 activate) probe "$candidate"; select_box "$candidate";;
 rollback) podman container exists workstation-kali; select_box workstation-kali;;
 check) probe "$(kali_active_box)";;
 *) exit 2;;
esac
