#!/usr/bin/env bash
# Regenerate only the managed application menu and launchers; no package installation.
set -Eeuo pipefail
[[ $EUID != 0 ]] || { echo 'Run as your ordinary desktop user, not root.' >&2; exit 1; }
ENGINE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "$ENGINE_DIR/kali-menu.sh"
source "$ENGINE_DIR/kali-selection.sh"
box=$(kali_active_box)
command -v distrobox >/dev/null && command -v podman >/dev/null || { echo 'Distrobox and Podman are required.' >&2; exit 1; }
podman container exists "$box" || { echo 'Existing rootless Kali container not found. Nothing changed.' >&2; exit 1; }
in_kali() { distrobox enter --no-tty --name "$box" -- "$@"; }
[[ $(in_kali dpkg-query -W '-f=${Status}' kali-linux-default) == 'install ok installed' ]] || { echo 'Kali Default is not fully installed. Nothing changed.' >&2; exit 1; }
state="$HOME/.local/state/debian-workstation"
# Do not alter the installer's latest-run pointer or its completion checkpoints.
umask 077
mkdir -p "$state/menu-refresh" "$state/backups"
RUN_DIR="$(mktemp -d "$state/menu-refresh/refresh-XXXXXXXX")"
BACKUP_DIR="$state/backups/menu-$(basename "$RUN_DIR")"
mkdir -p "$BACKUP_DIR/files"
: > "$BACKUP_DIR/index.tsv"
MANIFEST="$RUN_DIR/manifest.tsv"
DRY_RUN=0; FAILED=0
TARGET_DESKTOP=xfce
desktop=${XDG_CURRENT_DESKTOP:-}
if [[ ${desktop,,} == *gnome* ]]; then TARGET_DESKTOP=gnome; fi
say() { printf '%s\n' "$*"; }
record() { printf '%s\t%s\t%s\n' "$1" "$2" "${3:-}" >> "$MANIFEST"; }
manual() { say "$*"; record MANUAL "$*"; }
fail() { printf 'ERROR: %s\n' "$*" >&2; record FAILED "$*"; FAILED=$((FAILED+1)); }
backup() {
  local path="$1" rel="${1#/}"
  if [[ -e $path || -L $path ]]; then
    mkdir -p "$BACKUP_DIR/files/$(dirname "$rel")"
    cp -a -- "$path" "$BACKUP_DIR/files/$rel" || return 1
    printf 'EXISTED\t%s\n' "$path" >> "$BACKUP_DIR/index.tsv"
  else
    printf 'ABSENT\t%s\n' "$path" >> "$BACKUP_DIR/index.tsv"
  fi
}
put() {
  local dest="$1" mode="$2" tmp
  mkdir -p "$(dirname "$dest")"
  tmp="$(mktemp "$(dirname "$dest")/.workstation-menu.XXXXXXXX")"
  if ! cat > "$tmp" || ! chmod "$mode" "$tmp"; then rm -f -- "$tmp"; return 1; fi
  if [[ -f $dest && ! -L $dest ]] && cmp -s "$tmp" "$dest" && [[ $(stat -c %a "$dest") == "$mode" ]]; then rm -f -- "$tmp"; return 0; fi
  if ! backup "$dest" || ! mv -f -- "$tmp" "$dest"; then rm -f -- "$tmp"; return 1; fi
  record CONFIG "$dest"
}
if ! install_kali_menu_from_container; then
  echo "Menu refresh failed. Backup: $BACKUP_DIR" >&2
  exit 1
fi
# A failure recorded in a pipeline subshell still appears in the manifest.
if ((FAILED)) || grep -q '^FAILED' "$MANIFEST"; then
  echo "Menu refresh completed with errors. Report: $MANIFEST" >&2
  exit 1
fi
printf 'Kali menu refreshed. Inventory: %s/kali-inventory.tsv\nBackup: %s\n' "$RUN_DIR" "$BACKUP_DIR"
