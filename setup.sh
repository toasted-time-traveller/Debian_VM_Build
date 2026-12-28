#!/usr/bin/env bash
# Single entry point for the temporary GUI and non-GUI provisioning engine.
set -Eeuo pipefail
PROJECT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
ENGINE="$PROJECT_DIR/engine/workstation.sh"
PYTHON=/usr/bin/python3

usage() {
  cat <<'HELP'
Debian Workstation Manager
  ./setup.sh                    Start the temporary GTK graphical installer
  ./setup.sh --gui              Explicitly start the GUI
  ./setup.sh --automatic        Install the complete workstation without a GUI
  ./setup.sh --config FILE      Automatic installation using a saved profile
  ./setup.sh --plan             Preview the automatic installation without changes
  ./setup.sh --self-test        Run built-in tests
  ./setup.sh --repair           Repair the workstation without the GUI
  ./setup.sh --resume           Resume an interrupted installation
  ./setup.sh --refresh-kali-menu Regenerate existing Kali launchers without installing packages
  ./setup.sh --prepare-kali-v6  Build separate initialized Kali candidate
  ./setup.sh --activate-kali-v6 Switch menu to verified candidate
  ./setup.sh --rollback-kali-v6 Switch back to original container
  ./setup.sh --check-kali-services Check active container services
  ./setup.sh --repair-kali-auth [opts]  In-place V8 repair/upgrade of Kali container authorization
                                (real PAM + pkexec tests, backup, launcher + menu refresh)
        --diagnose-only | --verify-only | --rollback ID|latest | --mode auto|setuid|socket
  ./setup.sh --diagnose-kali-menu  Read-only report on why the Kali submenu is missing
  ./setup.sh --diagnose-kali-auth  Secret-free diagnostic snapshot only; nothing changed
  ./setup.sh --diagnose-kali-apps [name...] [--probe]  One report on why Kali GUI apps fail (logs, services, verdicts)
  ./setup.sh --verify-kali-auth    Real PAM + pkexec test of the current setup; nothing changed
  ./setup.sh --rollback-kali-auth [ID|latest]  Undo the last authorization repair
  ./setup.sh --audit-kali       Report desktop launch requirements without running tools
  ./setup.sh --help             Show this message
V9 modules (select with --only / --skip, or in the GUI): vm-integration, desktop-prefs, artex
  ./setup.sh --only artex       Docker + ARTEX (tools, browser, Ghidra, MCP, skills); manage with `artex-ctl`
  ./setup.sh --skip artex       Everything except the ~20 GB ARTEX build
  ./setup.sh --only desktop-prefs --dark-mode   Opt-in dark theme (never applied by default)
Other command-line options are forwarded to the provisioner.
HELP
}

[[ ${EUID} != 0 ]] || { echo 'Run as your normal desktop user, not with sudo.' >&2; exit 1; }
if [[ ${1:-} == --help || ${1:-} == -h ]]; then usage; exit 0; fi
case ${1:-} in
 --repair-kali-auth) shift; exec bash "$PROJECT_DIR/engine/kali-auth.sh" "$@";;
 --diagnose-kali-menu) exec bash "$PROJECT_DIR/engine/kali-menu-diag.sh";;
 --diagnose-kali-apps) shift; exec /usr/bin/python3 "$PROJECT_DIR/engine/assets/kali-app-diag.py" "$@";;
 --diagnose-kali-auth) exec bash "$PROJECT_DIR/engine/kali-auth.sh" --diagnose-only;;
 --verify-kali-auth) exec bash "$PROJECT_DIR/engine/kali-auth.sh" --verify-only;;
 --rollback-kali-auth) shift; exec bash "$PROJECT_DIR/engine/kali-auth.sh" --rollback "${1:-latest}";;
 --prepare-kali-v6) exec bash "$PROJECT_DIR/engine/kali-v6.sh" prepare;;
 --activate-kali-v6) exec bash "$PROJECT_DIR/engine/kali-v6.sh" activate;;
 --rollback-kali-v6) exec bash "$PROJECT_DIR/engine/kali-v6.sh" rollback;;
 --check-kali-services) exec bash "$PROJECT_DIR/engine/kali-v6.sh" check;;
 --audit-kali)
   source "$PROJECT_DIR/engine/kali-selection.sh"; box=$(kali_active_box); podman container exists "$box" || { echo 'Kali container not found.' >&2; exit 1; }
   state="${XDG_STATE_HOME:-$HOME/.local/state}/debian-workstation"; mkdir -p "$state"
   distrobox enter --no-tty --name "$box" -- python3 - < "$PROJECT_DIR/engine/assets/kali-audit.py" \
     | /usr/bin/python3 "$PROJECT_DIR/engine/assets/kali-audit-report.py" --out "$state/kali-audit-$(date +%Y%m%d-%H%M%S).txt"
   exit "${PIPESTATUS[1]}";;
esac
if [[ ${1:-} == --refresh-kali-menu ]]; then
  (($# == 1)) || { echo "Unexpected arguments to --refresh-kali-menu" >&2; exit 2; }
  exec bash "$PROJECT_DIR/engine/refresh-kali-menu.sh"
fi
if [[ ${1:-} == --plan ]]; then shift; exec bash "$ENGINE" --automatic --dry-run "$@"; fi
if [[ ${1:-} == --config ]]; then
  shift
  (($#)) || { echo 'Missing configuration filename.' >&2; exit 2; }
  profile_file="$1"; shift
  "$PYTHON" "$PROJECT_DIR/app/workstation_profile.py" --validate "$profile_file" || exit 2
  mapfile -d '' -t profile_args < <("$PYTHON" "$PROJECT_DIR/app/workstation_profile.py" --args "$profile_file")
  ((${#profile_args[@]} >= 2)) || { echo 'Invalid configuration arguments.' >&2; exit 2; }
  exec bash "$ENGINE" --automatic "${profile_args[@]}" "$@"
fi
if (($#)) && [[ ${1:-} != --gui ]]; then exec bash "$ENGINE" "$@"; fi

[[ -n ${DISPLAY:-} || -n ${WAYLAND_DISPLAY:-} ]] || {
  echo 'No graphical session detected. Run ./setup.sh --automatic instead.' >&2; exit 2;
}
[[ -x $PYTHON ]] || { echo 'System Python 3 is required.' >&2; exit 1; }

# Authentication is a precondition even when the GUI libraries are already present.
# Never start a privileged GTK process; sudo prompts remain in this terminal.
if ! command -v sudo >/dev/null || ! sudo -v; then
  [[ -t 0 ]] || { echo 'Root-password bootstrap requires an interactive terminal.' >&2; exit 1; }
  username="$(id -un)"
  [[ $username =~ ^[a-z_][a-z0-9_-]*\$?$ ]] || { echo 'Unexpected username.' >&2; exit 1; }
  echo "Sudo is not available for $username. Root authorisation can install sudo and grant sudo-group access."
  read -r -p 'Use the root account to enable sudo? [y/N] ' answer
  [[ $answer =~ ^[Yy]$ ]] || exit 0
  su --login root -c "apt-get update && apt-get install -y sudo && usermod -aG sudo $username" || exit 1
  echo 'Log out completely, log in again, then rerun ./setup.sh.'
  exit 75
fi

gtk_ready() {
  "$PYTHON" -c 'import gi; gi.require_version("Gtk", "3.0"); from gi.repository import Gtk' >/dev/null 2>&1
}

if ! gtk_ready; then
  echo 'The GTK GUI needs python3-gi and gir1.2-gtk-3.0.'
  echo 'These are ordinary Debian packages. Administrator authorisation is required.'
  echo 'Installing GTK dependencies from the configured Debian repositories...'
  sudo apt-get update
  sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y python3-gi gir1.2-gtk-3.0
  gtk_ready || { echo 'GTK still unavailable. Use ./setup.sh --automatic.' >&2; exit 1; }
fi

# A final authentication while the terminal has focus avoids opening the GUI
# with an expired sudo credential. Keep the terminal available during setup.
exec "$PYTHON" "$PROJECT_DIR/app/gui.py" --engine "$ENGINE"
