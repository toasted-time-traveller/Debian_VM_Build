# shellcheck shell=bash
# sourced from workstation.sh; shares the engine's execution state.
# Runs after vm-integration so a freshly mounted ~/HostShare can be added to Dolphin.
if module desktop-prefs; then
  desktop_prefs_module
  mark_complete desktop-prefs
fi
