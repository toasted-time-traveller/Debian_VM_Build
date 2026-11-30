#!/usr/bin/env bash
# Installed only as a user-level session helper; no privileged desktop writes.
set -u
[[ ${XDG_CURRENT_DESKTOP:-}${DESKTOP_SESSION:-} == *[Xx][Ff][Cc][Ee]* ]] || exit 0
command -v xfconf-query >/dev/null 2>&1 || exit 1
config="$HOME/.config/debian-workstation-manager/theme.conf"
wallpaper="$HOME/.local/share/backgrounds/security-workstation.svg"
[[ -r $config && -r $wallpaper ]] || exit 1
read -r theme_name icon_name < "$config"
[[ $theme_name == Arc-Dark || $theme_name == Farrell-Console ]] || exit 1
[[ $icon_name == Papirus-Dark ]] || exit 1

set_xfce() {
  local channel="$1" prop="$2" type="$3" value="$4"
  xfconf-query -c "$channel" -p "$prop" -s "$value" >/dev/null 2>&1 ||
    xfconf-query -c "$channel" -p "$prop" --create -t "$type" -s "$value" >/dev/null 2>&1
}

for attempt in 1 2 3 4 5; do
  xfconf-query -c xsettings -l >/dev/null 2>&1 && break
  sleep 2
done

failed=0
set_xfce xsettings /Net/ThemeName string "$theme_name" || failed=1
set_xfce xsettings /Net/IconThemeName string "$icon_name" || failed=1
set_xfce xfwm4 /general/theme string Arc-Dark || failed=1
set_xfce xsettings /Gtk/FontName string 'Noto Sans 10' || failed=1

# /last-image varies by connected output and workspace; update all existing
# entries, then create the common default path for an uninitialised XFCE setup.
mapfile -t paths < <(xfconf-query -c xfce4-desktop -l 2>/dev/null | grep '/last-image$' || true)
if ((${#paths[@]} == 0)); then
  paths=(/backdrop/screen0/monitordefault/workspace0/last-image)
  if [[ ${XDG_SESSION_TYPE:-} == x11 ]] && command -v xrandr >/dev/null; then
    while read -r monitor; do
      [[ $monitor =~ ^[[:alnum:]_.-]+$ ]] || continue
      paths+=("/backdrop/screen0/monitor${monitor}/workspace0/last-image")
    done < <(xrandr --query 2>/dev/null | awk '$2 == "connected" {print $1}')
  fi
fi
wallpaper_ok=0
for path in "${paths[@]}"; do
  if set_xfce xfce4-desktop "$path" string "$wallpaper" &&
     set_xfce xfce4-desktop "${path%/last-image}/image-style" int 5; then
    wallpaper_ok=1
  fi
done
((wallpaper_ok)) || failed=1

# Explicit user requirement: disable the screensaver, including at login.
set_xfce xfce4-screensaver /saver/enabled bool false || failed=1
if command -v xfce4-screensaver-command >/dev/null; then
  xfce4-screensaver-command --exit >/dev/null 2>&1 || true
fi
if [[ ${XDG_SESSION_TYPE:-} == x11 ]] && command -v xset >/dev/null; then
  xset s off >/dev/null 2>&1 || true
  xset s noblank >/dev/null 2>&1 || true
fi

[[ $(xfconf-query -c xsettings -p /Net/ThemeName 2>/dev/null) == "$theme_name" ]] || failed=1
[[ $(xfconf-query -c xfce4-screensaver -p /saver/enabled 2>/dev/null) == false ]] || failed=1
if ((failed)); then
  printf 'WARNING: Some XFCE settings did not apply; inspect the desktop session and /last-image properties.\n' >&2
  exit 1
fi
printf 'XFCE theme and screensaver settings verified.\n'
