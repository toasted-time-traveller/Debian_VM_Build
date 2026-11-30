#!/usr/bin/env bash
# Disposable, non-destructive desktop integration fixtures.
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
fixture="$(mktemp -d)"
trap 'rm -r -- "$fixture"' EXIT
export HOME="$fixture/home" TEST_XFCONF_LOG="$fixture/xfconf.log"
mkdir -p "$HOME/.config/debian-workstation-manager" "$HOME/.local/share/backgrounds" "$fixture/bin" "$fixture/run"
printf 'Arc-Dark Papirus-Dark\n' > "$HOME/.config/debian-workstation-manager/theme.conf"
printf '<svg/>\n' > "$HOME/.local/share/backgrounds/security-workstation.svg"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "$TEST_XFCONF_LOG"\ncase "$*" in *"-p /Net/ThemeName"*) echo Arc-Dark;; *"-p /saver/enabled"*) echo false;; *"-c xfce4-desktop -l"*) echo /backdrop/screen0/monitor0/workspace0/last-image;; esac\nexit 0\n' > "$fixture/bin/xfconf-query"
chmod +x "$fixture/bin/xfconf-query"
PATH="$fixture/bin:/usr/bin:/bin" XDG_CURRENT_DESKTOP=XFCE XDG_SESSION_TYPE=wayland \
  bash "$ROOT/engine/assets/apply-xfce.sh" > "$fixture/theme-output"
grep -q 'verified' "$fixture/theme-output"
grep -q '/last-image' "$TEST_XFCONF_LOG"
grep -q '/saver/enabled' "$TEST_XFCONF_LOG"
grep -q 'Farrell-Console' "$ROOT/engine/modules/04-appearance.sh"
echo '[PASS] XFCE theme, wallpaper and screensaver fixture'

# Mock Distrobox's inventory. Only the temporary HOME is written.
(
  source "$ROOT/engine/kali-menu.sh"
  DRY_RUN=0; RUN_DIR="$fixture/run"; MANIFEST="$fixture/manifest"
  say() { :; }; manual() { :; }; fail() { echo "FAIL: $*" >&2; exit 1; }
  record() { printf '%s\t%s\t%s\n' "$1" "$2" "${3:-}" >> "$MANIFEST"; }
  put() { mkdir -p "$(dirname "$1")"; tee "$1" >/dev/null; }
  in_kali() {
    printf '%s\n' /usr/share/applications/wireshark.desktop /usr/share/applications/zenmap.desktop
  }
  install_kali_menu_from_container
)
/usr/bin/python3 - "$HOME" <<'PY'
import pathlib
import sys
import xml.etree.ElementTree as ET
base = pathlib.Path(sys.argv[1])
for prefix in ('applications-merged', 'xfce-applications-merged'):
    menu = base / '.config' / 'menus' / prefix / 'debian-kali-tools.menu'
    root = ET.fromstring(menu.read_text())
    assert root.find('./Menu/Name').text == 'Kali'
    assert root.find('./Menu/Include/Category').text == 'X-Kali-Tools'
assert (base / '.local/share/applications/debian-kali-wireshark.desktop').exists()
assert (base / '.local/share/applications/debian-kali-zenmap.desktop').exists()
PY
echo '[PASS] Distrobox-driven Kali launcher enumeration and XDG menu fixtures'
