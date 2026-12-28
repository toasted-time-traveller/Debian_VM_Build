#!/usr/bin/env bash
# Read-only diagnostic: why is the managed "Kali" application submenu missing?
# Changes nothing. Prints no passwords, hashes or tokens.
set -u
H="$HOME"; st="$H/.local/state/debian-workstation"; sh="$H/.local/share/debian-workstation"
apps="$H/.local/share/applications"; dirs="$H/.local/share/desktop-directories"
verdicts=()
v() { verdicts+=("$1"); }
hdr() { printf '\n== %s ==\n' "$1"; }

hdr 'Session'
printf 'desktop=%s prefix=%s session=%s\n' "${XDG_CURRENT_DESKTOP:-unset}" "${XDG_MENU_PREFIX:-unset}" "${XDG_SESSION_TYPE:-unset}"
printf 'XDG_CONFIG_HOME=%s XDG_DATA_HOME=%s\n' "${XDG_CONFIG_HOME:-unset}" "${XDG_DATA_HOME:-unset}"
printf 'boot=%s\n' "$(uptime -s 2>/dev/null)"
if [[ -n ${XDG_CONFIG_HOME:-} && $XDG_CONFIG_HOME != "$H/.config" ]]; then v "XDG_CONFIG_HOME is not ~/.config: the installer writes menu files to ~/.config/menus, which the session will not read."; fi
if [[ -n ${XDG_DATA_HOME:-} && $XDG_DATA_HOME != "$H/.local/share" ]]; then v "XDG_DATA_HOME is not ~/.local/share: launchers and .directory files are being written where the session does not look."; fi

hdr 'Container'
box=workstation-kali; [[ -f $sh/active-kali-box ]] && IFS= read -r box < "$sh/active-kali-box"
echo "active-kali-box: $box"
if command -v podman >/dev/null; then
  if podman container exists "$box" 2>/dev/null; then echo "container exists: yes ($(podman inspect -f '{{.State.Status}}' "$box" 2>/dev/null))"
  else echo 'container exists: NO'; v "Container '$box' not found by rootless podman (check: podman ps -a; and that you are the same user)."; fi
else echo 'podman: not installed'; v 'podman missing.'; fi
command -v distrobox >/dev/null && echo "distrobox: $(command -v distrobox)" || { echo 'distrobox: not on PATH'; v 'distrobox not on PATH: the Kali Terminal entry is hidden by TryExec.'; }

hdr 'Managed files'
chk() { if [[ -e $1 ]]; then printf '  [OK]      %s\n' "$1"; else printf '  [MISSING] %s\n' "$1"; return 1; fi; }
miss=0
chk "$dirs/debian-kali-tools.directory" || miss=1
for g in General Reconnaissance Vulnerability Web Passwords Wireless Exploitation Sniffing Forensics Reverse Reporting Other; do chk "$dirs/debian-kali-$g.directory" >/dev/null || { printf '  [MISSING] %s\n' "$dirs/debian-kali-$g.directory"; miss=1; }; done
for d in applications-merged xfce-applications-merged; do chk "$H/.config/menus/$d/debian-kali-tools.menu" || miss=1; done
chk "$H/.local/bin/debian-kali-launch" || miss=1
chk "$H/.local/lib/debian-workstation/kali-desktop-launch.py" || miss=1
((miss)) && v 'Managed menu/directory/launcher files are missing: run  bash setup.sh --refresh-kali-menu'
n=$(ls "$apps"/debian-kali-*.desktop 2>/dev/null | wc -l); echo "launcher .desktop files: $n"
((n == 0)) && v 'No debian-kali-*.desktop launchers exist: run  bash setup.sh --refresh-kali-menu'

hdr 'Menu XML'
for d in applications-merged xfce-applications-merged; do
  f="$H/.config/menus/$d/debian-kali-tools.menu"; [[ -f $f ]] || continue
  if command -v xmllint >/dev/null; then
    if xmllint --noout "$f" 2>/tmp/.kmd.$$; then echo "  [OK] well-formed: $f"; else echo "  [BAD] $f"; head -3 /tmp/.kmd.$$; v "$f is not well-formed XML; the whole submenu is dropped."; fi; rm -f /tmp/.kmd.$$
  else
    /usr/bin/python3 -I - "$f" <<'PY' || v "$f is not well-formed XML."
import sys, xml.etree.ElementTree as ET
try: ET.parse(sys.argv[1]); print('  [OK] well-formed:', sys.argv[1])
except Exception as e: print('  [BAD]', sys.argv[1], e); sys.exit(1)
PY
  fi
done
echo '-- system menu files that merge user directories:'
ls /etc/xdg/menus/*.menu 2>/dev/null | sed 's/^/  /'
for m in /etc/xdg/menus/xfce-applications.menu /etc/xdg/menus/gnome-applications.menu /etc/xdg/menus/applications.menu; do
  [[ -f $m ]] && printf '  %s: DefaultMergeDirs=%s MergeDir=%s\n' "$m" "$(grep -c DefaultMergeDirs "$m")" "$(grep -c '<MergeDir>' "$m")"
done
echo '-- other user menu files (anything here can shadow or break merging):'
find "$H/.config/menus" -maxdepth 2 -type f 2>/dev/null | sed 's/^/  /'
[[ -f $H/.config/menus/xfce-applications.menu ]] && v "~/.config/menus/xfce-applications.menu overrides the system menu entirely; a stale copy there hides merged submenus."

hdr 'Launchers that the menu would hide'
bad=0
for f in "$apps"/debian-kali-*.desktop; do
  [[ -f $f ]] || continue
  te=$(grep -m1 '^TryExec=' "$f" | cut -d= -f2-); [[ -z $te ]] && continue
  if [[ $te == /* ]]; then [[ -x $te ]] || { echo "  TryExec not executable: $te ($(basename "$f"))"; bad=$((bad+1)); }
  else command -v "$te" >/dev/null || { echo "  TryExec not on PATH: $te ($(basename "$f"))"; bad=$((bad+1)); }; fi
done
echo "launchers hidden by TryExec: $bad of $n"
((n > 0 && bad == n)) && v 'EVERY Kali launcher fails its TryExec test, so the submenu is empty and hidden. See the TryExec lines above.'
if command -v desktop-file-validate >/dev/null; then
  ((n)) && { inv=$(desktop-file-validate "$apps"/debian-kali-*.desktop 2>&1 | grep -c -i error); echo "desktop-file-validate errors: $inv"; }
fi

hdr 'Evidence of deletion (restore / rollback / refresh)'
for b in "$st"/backups/* "$st"/restore-safety/*; do
  [[ -f $b/index.tsv ]] || continue
  if grep -q -E 'debian-kali-tools\.menu|debian-kali-tools\.directory' "$b/index.tsv"; then
    printf '  %s  %s\n' "$(stat -c %y "$b" | cut -c1-19)" "$(basename "$b"): $(grep -c . "$b/index.tsv") entries; menu-file rows: $(grep -c -E 'debian-kali-tools' "$b/index.tsv") (ABSENT rows are deleted by --restore)"
  fi
done | sort | tail -15
rs=$(compgen -G "$st/restore-safety/*" || true)
[[ -n $rs ]] && printf '%s\n' "$rs" | tail -3 | sed 's/^/  restore run: /'
[[ -n $rs ]] && v 'A --restore ran at some point (restore-safety exists); restoring an early backup deletes files recorded as ABSENT then, including the Kali menu files.'
echo '-- last menu refresh manifests:'
for m in $(compgen -G "$st/menu-refresh/*/" | xargs -r ls -1dt 2>/dev/null | head -3); do
  printf '  %s  FAILED lines: %s\n' "$m" "$(grep -c '^FAILED' "$m/manifest.tsv" 2>/dev/null)"
  grep '^FAILED' "$m/manifest.tsv" 2>/dev/null | cut -f2- | head -3 | sed 's/^/    /'
done

hdr 'Menu cache'
ls -l "$H/.cache/menus" 2>/dev/null || echo '  (none)'
pgrep -a -u "$(id -u)" -f 'xfce4-panel|whiskermenu|garcon' 2>/dev/null | cut -c1-100 | sed 's/^/  /' || true

hdr 'VERDICT'
if ((${#verdicts[@]})); then printf ' * %s\n' "${verdicts[@]}"
else echo ' No file-level cause found. Files exist and parse; the likely cause is a stale menu cache/panel.'
  echo ' After any refresh, reload the menu:  xfce4-panel -r   (or log out and back in).'; fi
echo; echo 'Nothing was changed. Fix with:  bash setup.sh --refresh-kali-menu'
