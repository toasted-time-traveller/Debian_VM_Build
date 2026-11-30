# sourced from workstation.sh; shares the engine's execution state.
if module power; then
  install_packages xfce4-power-manager x11-xserver-utils xfconf
  # On laptops a global suspend ban also prevents suspend triggered by closing
  # the lid; preserve the lid's effective safety behaviour on portable machines.
  chassis="$(cat /sys/class/dmi/id/chassis_type 2>/dev/null || true)"
  if [[ $chassis =~ ^(8|9|10|14|30|31|32)$ ]]; then
    manual 'Portable hardware detected: system-wide suspend ban skipped to preserve effective lid-close suspend. XFCE idle suspend remains disabled.'
  else
    put_root /etc/systemd/sleep.conf.d/90-workstation-no-idle-sleep.conf 644 <<'EOF'
[Sleep]
AllowSuspend=no
AllowHibernation=no
AllowSuspendThenHibernate=no
AllowHybridSleep=no
EOF
  fi
  xfset xfce4-power-manager /xfce4-power-manager/blank-on-ac int 0
  xfset xfce4-power-manager /xfce4-power-manager/blank-on-battery int 0
  xfset xfce4-power-manager /xfce4-power-manager/dpms-enabled bool false
  for property in dpms-on-ac-sleep dpms-on-ac-off dpms-on-battery-sleep dpms-on-battery-off; do
    xfset xfce4-power-manager "/xfce4-power-manager/$property" int 0
  done
  xfset xfce4-power-manager /xfce4-power-manager/inactivity-on-ac int 0
  xfset xfce4-power-manager /xfce4-power-manager/inactivity-on-battery int 0
  # Explicit requirement: never start the XFCE screensaver automatically.
  # A separate lock opt-in remains available below; it is not a substitute for
  # the independently controlled /saver/enabled property.
  xfset xfce4-screensaver /saver/enabled bool false
  if ((!DRY_RUN)) && [[ -n ${DBUS_SESSION_BUS_ADDRESS:-} ]] && command -v xfce4-screensaver-command >/dev/null; then
    xfce4-screensaver-command --exit >/dev/null 2>&1 || true
  fi
  manual 'XFCE screensaver is disabled on request. This may also remove automatic locking; lock manually when leaving the workstation.'
  if ((ALLOW_LOCK_CHANGE)); then
    xfset xfce4-screensaver /lock/enabled bool false
    manual 'Automatic locking was disabled at your request; lock manually when leaving your machine.'
  else
    manual 'Automatic screen lock was NOT disabled. If your locker blanks the screen, adjust its timeout manually; disabling the lock reduces security.'
  fi
  put "$HOME/.local/bin/workstation-x11-awake" 755 <<'EOF'
#!/usr/bin/env bash
[[ ${XDG_SESSION_TYPE:-} == x11 && -n ${DISPLAY:-} ]] || exit 0
command -v xset >/dev/null || exit 0
xset s off
xset s noblank
xset -dpms
EOF
  put "$HOME/.config/autostart/workstation-x11-awake.desktop" 644 <<EOF
[Desktop Entry]
Type=Application
Name=Keep X11 display awake
Exec=$HOME/.local/bin/workstation-x11-awake
OnlyShowIn=XFCE;
X-GNOME-Autostart-enabled=true
EOF
  if [[ ${XDG_SESSION_TYPE:-} == x11 ]] && ((!DRY_RUN)); then run "$HOME/.local/bin/workstation-x11-awake" || fail 'Could not set active X11 display';
  else manual 'Wayland or no active X11 session: xset cannot control compositor display blanking; verify compositor settings.'; fi
  manual 'Restart the system manually for systemd sleep policy changes to take full effect. Closing a laptop lid retains existing behaviour.'
  mark_complete power
fi

