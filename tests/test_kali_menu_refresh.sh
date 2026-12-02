#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
fixture="$(mktemp -d)"
trap 'rm -r -- "$fixture"' EXIT
export HOME="$fixture/home" XDG_CURRENT_DESKTOP=XFCE
mkdir -p "$HOME/.local/state/debian-workstation" "$HOME/.local/share/applications" "$fixture/bin"
export PATH="$fixture/bin:$PATH"
state="$HOME/.local/state/debian-workstation"
printf 'original-run\n' > "$state/latest-run"
printf 'obsolete\n' > "$HOME/.local/share/applications/debian-kali-cli-obsolete.desktop"
printf 'unrelated\n' > "$HOME/.local/share/applications/unrelated.desktop"
cat > "$fixture/bin/podman" <<'MOCK'
#!/bin/bash
[[ "$*" == 'container exists workstation-kali' ]]
MOCK
cat > "$fixture/bin/distrobox" <<'MOCK'
#!/bin/bash
case "$*" in
  *dpkg-query*) printf 'install ok installed';;
  *'python3 -'*) cat >/dev/null; printf 'desktop\t/usr/share/applications/example.desktop\tGeneral\tExample\tdesktop\n';;
  *) echo 'Unexpected command' >&2; exit 1;;
esac
MOCK
chmod +x "$fixture/bin/"*
bash "$ROOT/setup.sh" --refresh-kali-menu
[[ $(cat "$state/latest-run") == original-run ]]
[[ ! -e "$HOME/.local/share/applications/debian-kali-cli-obsolete.desktop" ]]
[[ $(cat "$HOME/.local/share/applications/unrelated.desktop") == unrelated ]]
[[ -x "$HOME/.local/bin/debian-kali-launch" ]]
[[ -f "$HOME/.local/lib/debian-workstation/kali-desktop-launch.py" ]]
[[ -f "$HOME/.local/share/applications/debian-kali-desktop-example.desktop" ]]
find "$state/backups" -name debian-kali-cli-obsolete.desktop | grep -q .
echo '[PASS] Menu-only refresh, scoped backups, stale launcher cleanup and preserved latest-run pointer'
