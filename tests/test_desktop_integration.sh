#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
pattern='--theme|Farrell-Console|/Net/ThemeName|/Net/IconThemeName|/last-image|gtk-theme-name|gtk-icon-theme-name|theme.conf|apply-xfce'
# V8: never let a missing search tool turn into a silent pass (V7.1 used `if rg ...`, which passes when rg is absent).
if command -v rg >/dev/null; then search=(rg -n --); elif command -v grep >/dev/null; then search=(grep -rnE --); else echo '[FAIL] neither rg nor grep available' >&2; exit 1; fi
if "${search[@]}" "$pattern" "$ROOT/app" "$ROOT/engine"; then
  echo '[FAIL] Desktop theme modification code remains' >&2
  exit 1
fi
echo '[PASS] No desktop theme, icon, or wallpaper changes in app and engine'
fixture="$(mktemp -d)"
trap 'rm -r -- "$fixture"' EXIT
export HOME="$fixture/home"
mkdir -p "$HOME" "$fixture/run"
(
  source "$ROOT/engine/kali-menu.sh"
  DRY_RUN=0; RUN_DIR="$fixture/run"; MANIFEST="$fixture/manifest"; ENGINE_DIR="$ROOT/engine"; TARGET_DESKTOP=xfce
  say() { :; }; manual() { :; }; fail() { echo "FAIL: $*" >&2; exit 1; }
  record() { printf '%s\t%s\t%s\n' "$1" "$2" "${3:-}" >> "$MANIFEST"; }
  put() { mkdir -p "$(dirname "$1")"; tee "$1" >/dev/null; }
  in_kali() {
    printf 'desktop\t/usr/share/applications/wireshark.desktop\tSniffing\tWireshark\tdesktop\n'
    printf 'desktop\t/usr/share/applications/zenmap.desktop\tReconnaissance\tZenmap\tdesktop\n'
    printf 'desktop-terminal\t/usr/share/applications/example-terminal.desktop\tOther\tExample terminal\tdesktop\n'
    printf 'cli\tnmap\tReconnaissance\tnmap\tnmap\n'
    printf 'cli\tjohn\tPasswords\tjohn\tjohn\n'
    printf 'cli\t/opt/kali/bin/forensic-tool\tForensics\tforensic-tool\tforensic-tools\n'
  }
  install_kali_menu_from_container
)
/usr/bin/python3 - "$HOME" <<'PY'
import pathlib, sys, xml.etree.ElementTree as ET
base = pathlib.Path(sys.argv[1])
for prefix in ('applications-merged', 'xfce-applications-merged'):
    root = ET.fromstring((base / '.config/menus' / prefix / 'debian-kali-tools.menu').read_text())
    assert root.find('./Menu/Name').text == 'Kali'
    names = [node.text for node in root.findall('./Menu/Menu/Name')]
    assert 'Reconnaissance' in names and 'Forensics' in names and 'Passwords' in names
for app in ('desktop-wireshark', 'desktop-zenmap', 'cli-nmap', 'cli-john', 'cli-_opt_kali_bin_forensic-tool'):
    assert (base / '.local/share/applications' / f'debian-kali-{app}.desktop').exists()
assert 'Terminal=true' in (base / '.local/share/applications/debian-kali-cli-nmap.desktop').read_text()
assert 'Terminal=true' in (base / '.local/share/applications/debian-kali-desktop-example-terminal.desktop').read_text()
assert 'desktop-terminal' in (base / '.local/share/applications/debian-kali-desktop-example-terminal.desktop').read_text()
assert 'Terminal=false' in (base / '.local/share/applications/debian-kali-desktop-wireshark.desktop').read_text()
assert (base / '.local/lib/debian-workstation/kali-desktop-launch.py').exists()
assert 'X-Kali-Passwords' in (base / '.local/share/applications/debian-kali-cli-john.desktop').read_text()
PY
echo '[PASS] Mocked categorized Kali desktop and CLI launcher generation'
