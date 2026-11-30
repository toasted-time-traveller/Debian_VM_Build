#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
gnome_plan="$(bash "$ROOT/setup.sh" --automatic --dry-run --desktop gnome --only desktop,power)"
[[ $gnome_plan == *'desktop=gnome'* ]]
[[ $gnome_plan == *'gnome-shell'* ]]
[[ $gnome_plan == *'GNOME idle-delay'* ]]
[[ $gnome_plan != *'xfce4-power-manager'* ]]
xfce_plan="$(bash "$ROOT/setup.sh" --automatic --dry-run --desktop xfce --only desktop,power)"
[[ $xfce_plan == *'desktop=xfce'* ]]
[[ $xfce_plan == *'xfce4-power-manager'* ]]
[[ $xfce_plan != *'gnome-shell'* ]]
if bash "$ROOT/setup.sh" --automatic --dry-run --desktop unsupported --only desktop >/dev/null 2>&1; then
  echo '[FAIL] unsupported desktop was accepted' >&2
  exit 1
fi
echo '[PASS] GNOME and XFCE desktop-specific plans; unsupported desktop rejected'
