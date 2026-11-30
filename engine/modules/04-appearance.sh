# sourced from workstation.sh; shares the engine's execution state.
if module appearance; then
  install_packages arc-theme papirus-icon-theme fonts-firacode fonts-noto-core xfce4-terminal xfce4-settings
  case "$THEME" in
    terminal) theme_bg='#090B0D'; theme_secondary='#101619'; theme_accent='#21D4A3'; theme_green='#21D4A3'; theme_menu='#135D4D';;
    minimal) theme_bg='#13151C'; theme_secondary='#242936'; theme_accent='#8494B7'; theme_green='#A7BDD7'; theme_menu='#46556D';;
    *) theme_bg='#05090D'; theme_secondary='#0B1219'; theme_accent='#DB304B'; theme_green='#35F6A0'; theme_menu='#842338';;
  esac
  theme_gui=Arc-Dark
  if [[ $THEME == cinematic ]]; then
    theme_gui=Farrell-Console
    # A genuine user-owned GTK theme, layered over Debian's Arc-Dark package.
    # No film image, proprietary font or downloadable unofficial theme used.
    put "$HOME/.themes/Farrell-Console/gtk-3.0/gtk.css" 644 <<'GTKCSS'
@import url("/usr/share/themes/Arc-Dark/gtk-3.0/gtk.css");
@define-color theme_selected_bg_color #DB304B;
@define-color theme_selected_fg_color #FFFFFF;
@define-color theme_fg_color #D7F7E7;
@define-color theme_bg_color #05090D;
@define-color theme_accent_color #35F6A0;
window.background, .background { background-color: #080E14; color: #D7F7E7; }
headerbar, .titlebar { background-color: #0B1219; color: #D7F7E7; }
selection, *:selected { background-color: #842338; color: #FFFFFF; }
.xfce4-panel, #XfcePanelWindow { background-color: #0B1219; color: #35F6A0; }
.xfce4-panel button:hover, menuitem:hover { background-color: #842338; }
GTKCSS
    put "$HOME/.themes/Farrell-Console/index.theme" 644 <<'META'
[Desktop Entry]
Type=X-GNOME-Metatheme
Name=Farrell Console
Comment=Die Hard 4.0 inspired cinematic Debian XFCE theme
GtkTheme=Farrell-Console
MetacityTheme=Arc-Dark
IconTheme=Papirus-Dark
META
  fi
  put "$HOME/.local/share/backgrounds/security-workstation.svg" 644 < <(
    sed -e "s/#101218/$theme_bg/g" -e "s/#191D26/$theme_secondary/g" \
      -e "s/#B52B40/$theme_accent/g" -e "s/#48D597/$theme_green/g" <<'SVG'
<svg xmlns="http://www.w3.org/2000/svg" width="2560" height="1440" viewBox="0 0 2560 1440">
 <defs><linearGradient id="b" x2="1" y2="1"><stop stop-color="#101218"/><stop offset="1" stop-color="#191D26"/></linearGradient>
 <pattern id="g" width="72" height="72" patternUnits="userSpaceOnUse"><path d="M72 0H0V72" fill="none" stroke="#8993A4" stroke-opacity=".12"/></pattern></defs>
 <rect width="2560" height="1440" fill="url(#b)"/><rect width="2560" height="1440" fill="url(#g)"/>
 <path d="M0 1180L820 360 1330 870 2160 40" stroke="#B52B40" stroke-opacity=".38" stroke-width="4" fill="none"/>
 <circle cx="1880" cy="670" r="340" stroke="#B52B40" stroke-opacity=".35" stroke-width="5" fill="none"/>
 <circle cx="1880" cy="670" r="230" stroke="#48D597" stroke-opacity=".18" stroke-width="3" fill="none"/>
 <text x="170" y="640" font-size="112" font-family="monospace" font-weight="bold" fill="#D8DEE9">DEBIAN // 13</text>
 <text x="178" y="720" font-size="32" font-family="monospace" letter-spacing="9" fill="#48D597">SECURITY WORKSTATION</text>
 <text x="178" y="880" font-size="24" font-family="monospace" fill="#8993A4">[ SYSTEM ONLINE ]   [ THINK // ANALYSE // BUILD ]</text>
 <g fill="none" stroke="#48D597" stroke-opacity=".23" stroke-width="2">
  <path d="M1510 670h740M1880 300v740"/><path d="M1660 450l440 440M2100 450l-440 440"/>
  <circle cx="1880" cy="670" r="390" stroke-dasharray="11 19"/>
 </g>
 <g font-family="monospace" fill="#8993A4" font-size="18">
  <text x="172" y="1020">NODE_01  /  DEBIAN TRIXIE</text>
  <text x="172" y="1060">STATUS   /  USER CONTROLLED</text>
  <text x="172" y="1100" fill="#B52B40">■</text>
  <text x="212" y="1100">RESEARCH  //  BUILD  //  VERIFY</text>
 </g>
</svg>
SVG
  )
  # Source-of-truth settings remain in the user account, not XFCE's setup GUI.
  put "$HOME/.config/debian-workstation-manager/theme.conf" 600 <<SETTINGS
${theme_gui} Papirus-Dark
SETTINGS
  xfset xsettings /Net/ThemeName string "$theme_gui"
  xfset xsettings /Net/IconThemeName string Papirus-Dark
  xfset xfwm4 /general/theme string Arc-Dark
  xfset xsettings /Gtk/FontName string 'Noto Sans 10'
  xfset xfce4-panel /panels/dark-mode bool true
  if command -v xfconf-query >/dev/null && [[ -n ${DBUS_SESSION_BUS_ADDRESS:-} ]]; then
    mapfile -t props < <(xfconf-query -c xfce4-desktop -l 2>/dev/null | grep -E '/last-image$' || true)
    if ((${#props[@]})); then
      for prop in "${props[@]}"; do
        xfset xfce4-desktop "$prop" string "$HOME/.local/share/backgrounds/security-workstation.svg"
        xfset xfce4-desktop "${prop%/last-image}/image-style" int 5
      done
    else manual 'XFCE monitor/workspace wallpaper properties not initialised; select the generated wallpaper once after graphical login.'; fi
  else manual 'Set wallpaper after logging in to XFCE (no active session bus).'; fi
  ini_set "$HOME/.config/gtk-3.0/settings.ini" Settings gtk-theme-name "$theme_gui"
  ini_set "$HOME/.config/gtk-3.0/settings.ini" Settings gtk-icon-theme-name Papirus-Dark
  ini_set "$HOME/.config/gtk-3.0/settings.ini" Settings gtk-font-name 'Noto Sans 10'
  ini_set "$HOME/.config/gtk-3.0/settings.ini" Settings gtk-application-prefer-dark-theme 1
  managed_css "$HOME/.config/gtk-3.0/gtk.css" <<CSS
/* Restrained charcoal panels and burgundy selection accents. */
.xfce4-panel, #XfcePanelWindow { background-color: $theme_secondary; color: #D8DEE9; }
.xfce4-panel button:hover { background-color: #353241; }
menuitem:hover, menuitem:selected { background-color: $theme_menu; color: #ffffff; }
CSS
  ini_set "$HOME/.config/xfce4/terminal/terminalrc" Configuration FontName 'Fira Code 11'
  ini_set "$HOME/.config/xfce4/terminal/terminalrc" Configuration FontUseSystem FALSE
  ini_set "$HOME/.config/xfce4/terminal/terminalrc" Configuration ColorForeground '#DAFCE8'
  ini_set "$HOME/.config/xfce4/terminal/terminalrc" Configuration ColorBackground "$theme_bg"
  ini_set "$HOME/.config/xfce4/terminal/terminalrc" Configuration ColorCursor "$theme_green"
  ini_set "$HOME/.config/xfce4/terminal/terminalrc" Configuration ColorPalette "$theme_bg;$theme_accent;$theme_green;#C4A35A;#6387BD;#A678B0;#4DA7A0;#D8DEE9;#8993A4;#D95166;#6BF4B2;#E8C374;#7CA8E4;#C898D0;#70D7D0;#FFFFFF"
  ini_set "$HOME/.config/xfce4/terminal/terminalrc" Configuration ColorUseTheme FALSE
  ini_set "$HOME/.config/xfce4/terminal/terminalrc" Configuration ColorUseDarkPalette FALSE
  ini_set "$HOME/.config/xfce4/terminal/terminalrc" Configuration MiscAlwaysShowTabs FALSE

  # Persist across login: xfconfd may be absent during the installer run and
  # desktop/monitor properties may only exist when XFCE first starts.
  put "$HOME/.local/bin/debian-workstation-apply-xfce" 755 < "$ENGINE_DIR/assets/apply-xfce.sh"
  put "$HOME/.config/autostart/debian-workstation-apply-theme.desktop" 644 <<AUTOSTART
[Desktop Entry]
Type=Application
Name=Apply Debian Workstation Appearance
Comment=Keep XFCE wallpaper and theme consistent across login
Exec=$HOME/.local/bin/debian-workstation-apply-xfce
OnlyShowIn=XFCE;
Terminal=false
NoDisplay=true
X-GNOME-Autostart-enabled=true
AUTOSTART
  if [[ ${XDG_CURRENT_DESKTOP:-} == *XFCE* && -n ${DBUS_SESSION_BUS_ADDRESS:-} ]] && ((!DRY_RUN)); then
    bash "$HOME/.local/bin/debian-workstation-apply-xfce" ||
      manual 'XFCE verification incomplete; settings will be retried at next desktop login.'
  fi
  manual 'The XFCE login helper persists so later logins cannot silently restore the default theme. GTK4/libadwaita apps may ignore Arc-Dark.'
  mark_complete appearance
fi

