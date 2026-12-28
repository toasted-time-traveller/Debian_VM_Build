# shellcheck shell=bash
# sourced from workstation.sh — desktop preferences (V9).
#
# The ONLY file in app/ and engine/ allowed to contain theme-related settings
# (tests/test_desktop_integration.sh enforces that allowlist). Appearance is
# strictly opt-in: nothing below the "dark mode" function runs unless the user
# passed --dark-mode / ticked the GUI box. Wallpaper, icon theme, window layout
# and terminal colours are never touched, in any mode.
DARK_MODE="${DARK_MODE:-0}"

desktop_standard_dirs() {
  if command -v xdg-user-dirs-update >/dev/null 2>&1; then run xdg-user-dirs-update || true; fi
  local dir
  for dir in Desktop Documents Downloads Music Pictures Videos; do
    [[ -e $HOME/$dir ]] || { ((DRY_RUN)) && say "Would create $HOME/$dir" || mkdir -p "$HOME/$dir"; }
  done
}

desktop_dolphin_places() {
  local helper_src="$ENGINE_DIR/assets/dolphin-places.py"
  local helper="$HOME/.local/lib/debian-workstation/dolphin-places.py"
  local places="${XDG_DATA_HOME:-$HOME/.local/share}/user-places.xbel"
  local -a extra=()
  [[ -d $HOME/HostShare || -L $HOME/HostShare ]] && extra+=("$HOME/HostShare|Host share|folder-remote")
  put "$helper" 755 < "$helper_src"
  put "$HOME/.local/bin/workstation-dolphin-places" 755 <<EOF
#!/usr/bin/env bash
# Re-adds Documents/Downloads/... to Dolphin's Places panel (additive). Close Dolphin first.
pgrep -x dolphin >/dev/null && { echo 'Close Dolphin first; it rewrites this file on exit.' >&2; exit 1; }
exec /usr/bin/python3 -I "$helper" --file "$places" --home "\$HOME" "\$@"
EOF
  if pgrep -x dolphin >/dev/null 2>&1; then
    manual 'Dolphin is running: its Places panel was not edited (Dolphin rewrites the file on exit). Close it and run workstation-dolphin-places.'; return 0
  fi
  if ((DRY_RUN)); then
    /usr/bin/python3 -I "$helper_src" --file "$places" --home "$HOME" --dry-run "${extra[@]/#/--extra=}" || true; return 0
  fi
  backup "$places" || return 1
  local out
  if out="$(/usr/bin/python3 -I "$helper" --file "$places" --home "$HOME" "${extra[@]/#/--extra=}" 2>&1)"; then
    say "Dolphin places: ${out//$'\n'/; }"; record CONFIG "$places"
  else fail "Dolphin places update failed: $out"; fi
  [[ -f $places ]] || manual 'Dolphin has not created its Places file yet; it will list these folders itself on first start. If any are missing afterwards, run workstation-dolphin-places.'
}

# Dark mode — OPT-IN ONLY (see header). XFCE: Greybird-dark widgets + window
# borders; GTK3/4 apps are asked to prefer dark; Qt/KDE apps (Dolphin) follow the
# GTK theme through QT_QPA_PLATFORMTHEME=gtk3. GNOME: colour-scheme prefer-dark.
desktop_dark_mode() {
  if ((!DARK_MODE)); then
    say 'Desktop appearance: not modified (dark mode is opt-in: --dark-mode).'; return 0
  fi
  if [[ $TARGET_DESKTOP == gnome ]]; then
    if ((DRY_RUN)); then say 'Would set GNOME colour-scheme to prefer-dark'; return 0; fi
    if [[ -n ${DBUS_SESSION_BUS_ADDRESS:-} ]] && command -v gsettings >/dev/null; then
      gsettings set org.gnome.desktop.interface color-scheme prefer-dark || fail 'GNOME dark colour-scheme failed'
    else manual 'GNOME dark mode needs a graphical session: run `gsettings set org.gnome.desktop.interface color-scheme prefer-dark`.'; fi
    return 0
  fi
  install_packages greybird-gtk-theme qt6-gtk-platformtheme qt5-gtk-platformtheme
  xfset xsettings /Net/ThemeName string Greybird-dark
  xfset xfwm4 /general/theme string Greybird-dark
  ini_set "$HOME/.config/gtk-3.0/settings.ini" Settings gtk-application-prefer-dark-theme 1
  ini_set "$HOME/.config/gtk-4.0/settings.ini" Settings gtk-application-prefer-dark-theme 1
  local file="$HOME/.xsessionrc" previous='' begin='# BEGIN WORKSTATION DARK MODE' end='# END WORKSTATION DARK MODE'
  [[ -f $file ]] && previous="$(awk -v b="$begin" -v e="$end" '$0==b{s=1;next} $0==e{s=0;next} !s{print}' "$file")"
  put "$file" 644 <<EOF
${previous}
$begin
export QT_QPA_PLATFORMTHEME=gtk3
$end
EOF
  manual 'Dark mode: log out and back in so Qt/KDE apps (Dolphin) pick up the dark palette.'
}

desktop_prefs_module() {
  install_packages dolphin kio-extras breeze-icon-theme xdg-user-dirs
  desktop_standard_dirs
  desktop_dolphin_places
  desktop_dark_mode
}
