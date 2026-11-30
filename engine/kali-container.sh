#!/usr/bin/env bash
# Kali is intentionally confined to a separate rootless Distrobox image.
# The Debian host never receives a Kali APT source or a system-wide Kali key.

KALI_BOX_NAME=workstation-kali
KALI_BOX_IMAGE=docker.io/kalilinux/kali-rolling:latest

in_kali() {
  distrobox enter --name "$KALI_BOX_NAME" -- "$@"
}

setup_kali_default() {
  local free_kib
  say 'Kali Default: genuine kali-linux-default metapackage in a separate Kali rolling container.'
  if ((DRY_RUN)); then
    run sudo apt-get install -y podman distrobox uidmap slirp4netns
    run distrobox create --name "$KALI_BOX_NAME" --image "$KALI_BOX_IMAGE" --home "$HOME/.local/share/debian-workstation/kali-home" --yes
    run distrobox enter --name "$KALI_BOX_NAME" -- sudo apt-get update
    run distrobox enter --name "$KALI_BOX_NAME" -- sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y kali-linux-default kali-menu libglib2.0-bin python3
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
      --home "$HOME/.local/share/debian-workstation/kali-home" --yes; then
      fail 'Could not create the Kali Distrobox. Review Podman rootless errors in the log.'
      return 0
    fi
  else
    say 'Reusing existing workstation-kali container.'
  fi
  say 'Updating the Kali container package catalogue (Debian host APT remains unchanged).'
  if ! in_kali sh -lc 'if [ "$(id -u)" -eq 0 ]; then apt-get update; else sudo apt-get update; fi'; then
    fail 'Kali container apt-get update failed.'
    return 0
  fi
  say 'Installing the authentic kali-linux-default metapackage; please allow plenty of time and disk space.'
  if ! in_kali sh -lc 'if [ "$(id -u)" -eq 0 ]; then DEBIAN_FRONTEND=noninteractive apt-get install -y kali-linux-default kali-menu libglib2.0-bin python3; else sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y kali-linux-default kali-menu libglib2.0-bin python3; fi'; then
    fail 'Kali default metapackage installation failed; no completion checkpoint will be made.'
    return 0
  fi
  if ! in_kali dpkg-query -W '-f=${Status}' kali-linux-default | grep -qx 'install ok installed'; then
    fail 'Kali package verification failed: kali-linux-default is not fully installed.'
    return 0
  fi
  record INSTALLED kali-linux-default kali-container
  install_kali_menu_from_container
}
