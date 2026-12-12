#!/usr/bin/env bash
# Kali is intentionally confined to a separate rootless Distrobox image.
# The Debian host never receives a Kali APT source or a system-wide Kali key.

source "$(dirname "${BASH_SOURCE[0]}")/kali-selection.sh"
KALI_BOX_NAME=$(kali_active_box) || return 1
KALI_BOX_IMAGE=docker.io/kalilinux/kali-rolling:latest

in_kali() {
  distrobox enter --name "$KALI_BOX_NAME" -- "$@"
}

# Apply retry flags to the actual archive download as well as metadata refresh.
kali_apt() {
  in_kali sh -c 'if [ "$(id -u)" -eq 0 ]; then exec env DEBIAN_FRONTEND=noninteractive apt-get "$@"; else exec sudo -n env DEBIAN_FRONTEND=noninteractive apt-get "$@"; fi' sh -o Acquire::Retries=5 -o Acquire::http::Timeout=45 -o Acquire::https::Timeout=45 -o Dpkg::Use-Pty=0 "$@"
}
kali_apt_ipv4() { kali_apt -o Acquire::ForceIPv4=true "$@"; }

setup_kali_default() {
  local free_kib
  say 'Kali Default: genuine kali-linux-default metapackage in a separate Kali rolling container.'
  if ((DRY_RUN)); then
    run sudo apt-get install -y podman distrobox uidmap slirp4netns
    run distrobox create --name "$KALI_BOX_NAME" --image "$KALI_BOX_IMAGE" --home "$HOME/.local/share/debian-workstation/kali-home" --init --additional-packages "systemd libpam-systemd dbus polkitd pkexec" --yes
    run distrobox enter --name "$KALI_BOX_NAME" -- sudo apt-get update
    run distrobox enter --name "$KALI_BOX_NAME" -- sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y kali-linux-default kali-menu libglib2.0-bin python3 systemd libpam-systemd dbus polkitd pkexec
    install_kali_menu_from_container
    return 0
  fi
  free_kib="$(df -Pk "$HOME" | awk 'NR==2 {print $4}')"
  if [[ $free_kib =~ ^[0-9]+$ ]] && ((free_kib < 18874368)); then
    fail 'Kali default may need 13+ GiB; at least 18 GiB free is required by this installer before pulling the image.'
    return 0
  fi
  install_packages podman distrobox uidmap slirp4netns fuse-overlayfs
  if ! command -v distrobox >/dev/null || ! command -v podman >/dev/null; then
    fail 'Kali container requires Podman and Distrobox; one or both are unavailable.'
    return 0
  fi
  if ! podman container exists "$KALI_BOX_NAME"; then
    say 'Downloading official Kali rolling image and creating the user container; this can take a long time.'
    mkdir -p "$HOME/.local/share/debian-workstation/kali-home"
    if ! distrobox create --name "$KALI_BOX_NAME" --image "$KALI_BOX_IMAGE" \
      --home "$HOME/.local/share/debian-workstation/kali-home" --init --additional-packages "systemd libpam-systemd dbus polkitd pkexec" --yes; then
      fail 'Could not create the Kali Distrobox. Review Podman rootless errors in the log.'
      return 0
    fi
  else
    say "Reusing existing $KALI_BOX_NAME container. For legacy service migration use setup.sh --prepare-kali-v6."
  fi
  say 'Updating the Kali container package catalogue (Debian host APT remains unchanged).'
  # Retry metadata and archive fetches in the existing container; never purge caches.
  if ! kali_apt update; then
    say 'Kali metadata refresh failed; retrying with IPv4.'
    if ! kali_apt_ipv4 update; then
      fail 'Kali container apt-get update failed after retry; see preceding APT errors.'
      return 0
    fi
  fi
  say 'Installing the authentic kali-linux-default metapackage; please allow plenty of time and disk space.'
  if ! kali_apt install -y kali-linux-default kali-menu libglib2.0-bin python3 systemd libpam-systemd dbus polkitd pkexec; then
    say 'Kali package installation failed; refreshing metadata and retrying once with IPv4. Existing downloads are retained where APT permits.'
    if ! kali_apt_ipv4 update || ! kali_apt_ipv4 install -y kali-linux-default kali-menu libglib2.0-bin python3 systemd libpam-systemd dbus polkitd pkexec; then
      fail 'Kali default metapackage installation failed after retry; see preceding APT errors. No completion checkpoint will be made.'
      return 0
    fi
  fi
  if ! in_kali dpkg-query -W '-f=${Status}' kali-linux-default | grep -qx 'install ok installed'; then
    fail 'Kali package verification failed: kali-linux-default is not fully installed.'
    return 0
  fi
  if in_kali sh -c '[ "$(cat /proc/1/comm)" = systemd ]'; then
    if ! in_kali sudo -n systemctl start dbus.service polkit.service || ! in_kali busctl --system status org.freedesktop.PolicyKit1; then
      fail 'Kali system authorization services unavailable; see --check-kali-services.'
      return 0
    fi
  else
    manual 'Legacy Kali container has no systemd PID 1; prepare a separate V6 candidate to enable services.'
  fi
  if ! bash "$ENGINE_DIR/kali-auth.sh" --install-assets-only >/dev/null 2>&1; then
    manual 'Could not install the V8 authorization helpers now; run bash setup.sh --repair-kali-auth later.'
  fi
  manual "For privileged graphical tools, run bash setup.sh --repair-kali-auth in an interactive host terminal to provision and verify container authorization. Ordinary tools need no password repair."
  record INSTALLED kali-linux-default kali-container
  install_kali_menu_from_container
}
