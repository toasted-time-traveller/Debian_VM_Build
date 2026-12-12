#!/usr/bin/env bash
set -Eeuo pipefail
ROOT=$(cd -- "$(dirname -- "$0")/.." && pwd)
f=$(mktemp -d); trap 'rm -rf "$f"' EXIT
export HOME="$f/home" XDG_CURRENT_DESKTOP=XFCE PATH="$f/bin:$PATH"
mkdir -p "$HOME/.local/share/debian-workstation" "$f/bin"
export TRACE="$f/trace" FIXTURE="$f"
cat > "$f/bin/podman" <<'MOCK'
#!/bin/bash
[[ $1 == container && $2 == exists && $3 =~ ^workstation-kali(-v6)?$ ]]
MOCK
cat > "$f/bin/distrobox" <<'MOCK'
#!/bin/bash
printf '%s\n' "$*" >> "$TRACE"
case "$*" in
  *'PID 1:'*) [[ ! -e $FIXTURE/fail-probe ]];;
  *dpkg-query*) printf 'install ok installed';;
  *'python3 -'*) cat >/dev/null; [[ ! -e $FIXTURE/fail-menu ]] || exit 1; printf 'desktop\t/usr/share/applications/example.desktop\tGeneral\tExample\tdesktop\n';;
  *) exit 1;;
esac
MOCK
chmod +x "$f/bin/"*
selector="$HOME/.local/share/debian-workstation/active-kali-box"
touch "$f/fail-probe"
if bash "$ROOT/setup.sh" --activate-kali-v6; then exit 1; fi
[[ ! -e $selector ]]
rm "$f/fail-probe"
bash "$ROOT/setup.sh" --activate-kali-v6
[[ $(cat "$selector") == workstation-kali-v6 ]]
grep -Fq -- '--name workstation-kali-v6 -- python3 -' "$TRACE"
bash "$ROOT/setup.sh" --rollback-kali-v6
[[ $(cat "$selector") == workstation-kali ]]
touch "$f/fail-menu"
if bash "$ROOT/setup.sh" --activate-kali-v6; then exit 1; fi
[[ $(cat "$selector") == workstation-kali ]]
! grep -E '(^| )(--root|rm|rmi)( |$)' "$TRACE"
echo '[PASS] V6 service gate, candidate selection, rollback and failed refresh rollback (mocked)'
