#!/usr/bin/env bash
# Debian 13 XFCE Security Workstation — modular backend
# Run as a normal user. Review before executing; never run the whole file with sudo.
# ShellCheck notes (pre-existing, behaviour verified by the test-suite, not changed in V9):
# SC2034 variables are consumed by the sourced module files; SC2155 date in a local;
# SC2337 grep -q in pipelines is intentional; SC1090 dynamic source of the module files.
# shellcheck disable=SC2034,SC2155,SC2337,SC1090
set -Eeuo pipefail
umask 077
ENGINE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=catalogue.sh
source "$ENGINE_DIR/catalogue.sh"
source "$ENGINE_DIR/upstream-tools.sh"
# shellcheck source=kali-menu.sh
source "$ENGINE_DIR/kali-menu.sh"
# shellcheck source=kali-container.sh
source "$ENGINE_DIR/kali-container.sh"
# shellcheck source=artex.sh
source "$ENGINE_DIR/artex.sh"
# shellcheck source=vm-integration.sh
source "$ENGINE_DIR/vm-integration.sh"
# shellcheck source=desktop-prefs.sh
source "$ENGINE_DIR/desktop-prefs.sh"

readonly MODULES=(base desktop power zsh applications security kali-default development backups vm-integration desktop-prefs artex)
DRY_RUN=0; ASSUME_YES=0; RESTORE=''; ONLY=''; SKIP=''; ALLOW_LOCK_CHANGE=0; TARGET_DESKTOP=auto
MODE=''; VERIFY_ONLY=0; LIST_BACKUPS=0; ALLOW_EXTERNAL=1
RESUME=0; REPAIR=0; UPDATE=0; REPORT=0; SELF_TEST=0; DARK_MODE=0
SECURITY_CATEGORIES='reconnaissance,web,passwords,forensics,reverse-engineering,auditing'
RUN_ID="$(date +%Y%m%d-%H%M%S)-$$"
STATE_ROOT="${XDG_STATE_HOME:-$HOME/.local/state}/debian-workstation"
RUN_DIR="$STATE_ROOT/runs/$RUN_ID"
BACKUP_DIR="$STATE_ROOT/backups/$RUN_ID"
LOG="$RUN_DIR/setup.log"; MANIFEST="$RUN_DIR/manifest.tsv"
declare -A SELECTED=(); declare -A SAVED=(); declare -a ACTIONS=()
SUCCESS=0; FAILED=0; SKIPPED=0; APT_REFRESHED=0; MODULE_INDEX=0
APT_READY=0; BOOTSTRAP_DONE=0

usage() {
  cat <<'HELP'
Debian 13 XFCE security workstation setup — GUI V9.1.0 engine
  --automatic         Full selection including Kali default (~13 GB+); sudo may prompt
  --desktop NAME      auto, xfce or gnome (auto detects active desktop)
  --interactive       Interactive text menu to select installation modules
  --resume            Continue the latest interrupted installation
  --repair            Idempotently repair the selected modules (all by default)
  --update            Update APT, Flatpak and pipx applications (no config changes)
  --report            Show recent setup runs and installation totals
  --self-test         Run non-destructive checks; syntax and optional ShellCheck
  --security-categories NAMES   Comma-separated security groups to install
  --only kali-default  Install genuine Kali default tools in a Distrobox container
  --dry-run           Print planned changes; creates no files or logs
  --only NAMES        Only these modules (comma separated)
  --skip NAMES        Skip these modules
  --yes               Skip initial confirmation (not restore confirmation)
  --restore PATH      Restore a backup directory from an earlier run (interactive)
  --list-backups      List previous configuration backup sets
  --verify            Check live installation without making any changes
  --no-external       Do not add LibreWolf/Flathub sources or install their apps
  --disable-idle-lock Also disable automatic XFCE screen locking (less secure)
  --dark-mode         Opt in: dark GTK/window theme (needs the desktop-prefs module; never applied by default)
  --help              Print this help
Modules: base,desktop,power,zsh,applications,security,kali-default,development,backups,vm-integration,desktop-prefs,artex
Default: interactive when a terminal is attached; automatic otherwise.
Interactive mode prefers whiptail when available, with a Bash menu fallback.
Use --automatic --dry-run to preview a full unattended installation.
Use --interactive --only power,zsh to preselect modules.
Automatic mode does not require --yes; only sudo authentication may prompt.
Backups are in ~/.local/state/debian-workstation/backups/.
HELP
}
while (($#)); do
  case "$1" in
    --dry-run) DRY_RUN=1;;
    --yes) ASSUME_YES=1;;
    --automatic) MODE=automatic; ASSUME_YES=1;;
    --desktop) shift; (($#)) || { echo 'Missing desktop name' >&2; exit 2; }; TARGET_DESKTOP="$1";;
    --interactive) MODE=interactive;;
    --resume) RESUME=1; MODE=automatic; ASSUME_YES=1;;
    --repair) REPAIR=1;;
    --update) UPDATE=1; MODE=automatic; ASSUME_YES=1;;
    --report) REPORT=1;;
    --self-test) SELF_TEST=1;;
    --security-categories) shift; (($#)) || { echo 'Missing security categories' >&2; exit 2; }; SECURITY_CATEGORIES="$1";;
    --verify) VERIFY_ONLY=1;;
    --list-backups) LIST_BACKUPS=1;;
    --no-external) ALLOW_EXTERNAL=0;;
    --disable-idle-lock) ALLOW_LOCK_CHANGE=1;;
    --dark-mode) DARK_MODE=1;;
    --only|--skip|--restore)
      flag="$1"; shift; (($#)) || { echo "Missing value for $flag" >&2; exit 2; }
      case "$flag" in --only) ONLY="$1";; --skip) SKIP="$1";; --restore) RESTORE="$1";; esac;;
    --help|-h) usage; exit 0;;
    *) echo "Unknown option: $1" >&2; usage; exit 2;;
  esac
  shift
done
case "$TARGET_DESKTOP" in auto|xfce|gnome) ;; *) echo "Unsupported desktop: $TARGET_DESKTOP" >&2; exit 2;; esac
validate_security_categories() {
  local category
  local -a requested
  [[ -n $SECURITY_CATEGORIES ]] || return 0
  IFS=, read -ra requested <<< "$SECURITY_CATEGORIES"
  for category in "${requested[@]}"; do
    case "$category" in reconnaissance|web|passwords|forensics|reverse-engineering|auditing) ;;
      *) echo "Unknown security category: $category" >&2; return 2;; esac
  done
}
validate_security_categories || exit 2

say() { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*"; }
warn() { say "WARNING: $*"; }
record() {
  if ((DRY_RUN)); then return; fi
  printf '%s\t%s\t%s\n' "$1" "$2" "${3:-}" >> "$MANIFEST"
}
manual() { warn "$*"; record MANUAL "$*"; }
fail() { warn "$*"; FAILED=$((FAILED+1)); record FAILED "$*"; }
skip() { say "SKIP: $*"; SKIPPED=$((SKIPPED+1)); record SKIPPED "$*"; }
run() {
  if ((DRY_RUN)); then printf '  [DRY RUN]'; printf ' %q' "$@"; printf '\n'; return 0; fi
  "$@"
}
on_error() { warn "Unexpected error at line $1 (code $2); see $LOG"; }
trap 'on_error "$LINENO" "$?"' ERR

[[ ${EUID} -ne 0 ]] || { echo 'Run as your normal user, not root or sudo.' >&2; exit 1; }
[[ -r /etc/os-release ]] || { echo 'Cannot determine OS.' >&2; exit 1; }
# shellcheck source=/dev/null
source /etc/os-release
[[ ${ID:-} == debian ]] || { echo 'Only Debian is supported.' >&2; exit 1; }
[[ ${VERSION_ID:-} == 13 ]] || { echo "This installer requires Debian 13; detected ${VERSION_ID:-unknown}." >&2; exit 2; }
command -v apt-get >/dev/null || { echo 'APT is required.' >&2; exit 1; }
[[ -d "$HOME" && -w "$HOME" ]] || { echo 'HOME must be writable.' >&2; exit 1; }
if [[ -z $MODE ]]; then
  if [[ -t 0 ]]; then MODE=interactive; else MODE=automatic; fi
fi
if [[ $TARGET_DESKTOP == auto ]]; then
  desktop_hint="${XDG_CURRENT_DESKTOP:-${DESKTOP_SESSION:-}}"
  case "${desktop_hint,,}" in
    *gnome*) TARGET_DESKTOP=gnome;;
    *xfce*) TARGET_DESKTOP=xfce;;
    *)
      if command -v xfce4-session >/dev/null && ! command -v gnome-session >/dev/null; then TARGET_DESKTOP=xfce
      elif command -v gnome-session >/dev/null && ! command -v xfce4-session >/dev/null; then TARGET_DESKTOP=gnome
      else
        echo 'Cannot uniquely detect XFCE or GNOME. Specify --desktop xfce or --desktop gnome.' >&2
        exit 2
      fi;;
  esac
fi
if [[ $MODE == interactive && ! -t 0 ]]; then
  echo 'Interactive mode needs a terminal; use --automatic or run in a terminal.' >&2; exit 2
fi

for name in "${MODULES[@]}"; do SELECTED[$name]=1; done
parse_selection() {
  local kind="$1" value="$2" name
  local -a names=()
  [[ -n $value ]] || return 0
  IFS=, read -ra names <<< "$value"
  for name in "${names[@]}"; do
    [[ -v SELECTED[$name] ]] || { echo "Unknown module: $name" >&2; exit 2; }
  done
  if [[ $kind == only ]]; then
    for name in "${MODULES[@]}"; do SELECTED[$name]=0; done
    for name in "${names[@]}"; do SELECTED[$name]=1; done
  else
    for name in "${names[@]}"; do SELECTED[$name]=0; done
  fi
}
parse_selection only "$ONLY"
parse_selection skip "$SKIP"
if [[ ${SELECTED[kali-default]} == 1 && $ALLOW_EXTERNAL == 0 ]]; then
  echo 'Kali Default needs an external Kali container image. Remove --no-external or skip kali-default.' >&2; exit 2
fi
if [[ ${SELECTED[artex]} == 1 && $ALLOW_EXTERNAL == 0 ]]; then
  echo 'ARTEX needs GitHub and container registries. Remove --no-external or skip artex.' >&2; exit 2
fi
if ((DARK_MODE)) && [[ ${SELECTED[desktop-prefs]} != 1 ]]; then
  echo '--dark-mode needs the desktop-prefs module (include it in --only, or do not pass --skip desktop-prefs).' >&2; exit 2
fi
if [[ ${SELECTED[security]} == 1 && -z $SECURITY_CATEGORIES ]]; then
  echo 'Select at least one security category when the security module is enabled.' >&2; exit 2
fi
if ((RESUME)); then
  [[ -r $STATE_ROOT/latest-run ]] || { echo 'No resumable run found.' >&2; exit 2; }
  saved_id="$(<"$STATE_ROOT/latest-run")"
  [[ $saved_id =~ ^[0-9]{8}-[0-9]{6}-[0-9]+$ ]] || { echo 'Unsafe saved run identifier' >&2; exit 2; }
  RUN_ID="$saved_id"; RUN_DIR="$STATE_ROOT/runs/$RUN_ID"; BACKUP_DIR="$STATE_ROOT/backups/$RUN_ID"
  LOG="$RUN_DIR/setup.log"; MANIFEST="$RUN_DIR/manifest.tsv"
  [[ -r $RUN_DIR/plan.tsv ]] || { echo 'Incomplete run has no saved plan.' >&2; exit 2; }
  for name in "${MODULES[@]}"; do SELECTED[$name]=0; done
  while IFS=$'\t' read -r item value; do
    case "$item" in
      module) [[ -v SELECTED[$value] ]] || exit 2; SELECTED[$value]=1;;
      theme) : ;; # Legacy V3 resume plan; never restore visual preferences.
      desktop) [[ $value == xfce || $value == gnome ]] || exit 2; TARGET_DESKTOP="$value";;
      external) [[ $value == 0 || $value == 1 ]] || exit 2; ALLOW_EXTERNAL="$value";;
      lock) [[ $value == 0 || $value == 1 ]] || exit 2; ALLOW_LOCK_CHANGE="$value";;
      dark-mode) [[ $value == 0 || $value == 1 ]] || exit 2; DARK_MODE="$value";;
      security-categories) SECURITY_CATEGORIES="$value"; validate_security_categories || exit 2;;
      operation) [[ $value == update ]] && UPDATE=1;;
    esac
  done < "$RUN_DIR/plan.tsv"
fi

if ((REPORT)); then
  echo 'Recent workstation runs:'
  if [[ -d $STATE_ROOT/runs ]]; then
    for report_dir in "$STATE_ROOT"/runs/*; do
      [[ -f $report_dir/manifest.tsv ]] || continue
      printf '%s\n' "$(basename "$report_dir")"
      awk -F '\t' '$1=="INSTALLED" {i++} $1=="FAILED" {f++} $1=="SKIPPED" {s++} END {printf "  installed=%d failed=%d skipped=%d\n",i,f,s}' "$report_dir/manifest.tsv"
      if [[ -d $report_dir/completed ]]; then
        printf '  modules complete:'
        for report_module in "${MODULES[@]}"; do
          [[ -f $report_dir/completed/$report_module ]] && printf ' %s' "$report_module"
        done
        printf '\n'
      fi
    done
  fi
  exit 0
fi


if ((LIST_BACKUPS)); then
  echo 'Available configuration backups:'
  if [[ -d $STATE_ROOT/backups ]]; then
    find "$STATE_ROOT/backups" -mindepth 2 -maxdepth 2 -name index.tsv -printf '%h\n' | sort
  fi
  exit 0
fi

# Interactive mode uses Bash's built-in read/select, not optional dialog packages.
# Choice 1 is the complete install; choice 2 customises modules.
interactive_menu() {
  local choice item idx current answer chosen
  local -a options=()
  if command -v whiptail >/dev/null && [[ -t 1 ]]; then
    choice="$(whiptail --title 'DEBIAN WORKSTATION 5.4' \
      --menu 'Choose installation mode' 18 75 6 \
      full 'Full automatic selection' custom 'Select individual modules' \
      cancel 'Cancel setup' 3>&1 1>&2 2>&3)" || exit 0
    case "$choice" in
      full) for item in "${MODULES[@]}"; do SELECTED[$item]=1; done;;
      custom)
        for item in "${MODULES[@]}"; do
          options+=("$item" "Install $item" "$([[ ${SELECTED[$item]} == 1 ]] && printf ON || printf OFF)")
        done
        chosen="$(whiptail --title 'SELECT MODULES' --separate-output \
          --checklist 'Space toggles, Enter confirms' 23 78 11 "${options[@]}" 3>&1 1>&2 2>&3)" || exit 0
        for item in "${MODULES[@]}"; do SELECTED[$item]=0; done
        while IFS= read -r item; do
          [[ -n $item ]] && [[ -v SELECTED[$item] ]] && SELECTED[$item]=1
        done <<< "$chosen";;
      *) exit 0;;
    esac
    whiptail --title 'INSTALLATION PLAN' --yesno 'Continue with the selected modules? Desktop appearance will not be changed.' 10 75 || exit 0
    return
  fi
  # Dependency-free alternate-screen fallback if whiptail is unavailable.
  if command -v tput >/dev/null && [[ ${TERM:-dumb} != dumb ]]; then
    tput smcup || true
    trap 'tput rmcup 2>/dev/null || true' EXIT
  fi
  local -a choices=('Full installation (all modules)' 'Choose modules' 'Preview current selection' 'Cancel')
  while :; do
    printf '\033[2J\033[H\033[1;32m╔══════════════════════════════════════════════════╗\n'
    printf '║    DEBIAN SECURITY WORKSTATION — VERSION 5.0   ║\n'
    printf '╚══════════════════════════════════════════════════╝\033[0m\n\n'
    printf ' 1) Full installation (all modules)\n 2) Choose modules\n'
    printf ' 3) Preview selected modules\n 4) Cancel\n'
    read -r -p 'Choose [1-4]: ' choice || exit 1
    case "$choice" in
      1) for item in "${MODULES[@]}"; do SELECTED[$item]=1; done; break;;
      2)
        while :; do
          printf '\nToggle a module number; 0 finishes selection:\n'
          for idx in "${!MODULES[@]}"; do
            item="${MODULES[$idx]}"
            printf ' %2d) [%s] %s\n' "$((idx+1))" "$([[ ${SELECTED[$item]} == 1 ]] && printf x || printf ' ')" "$item"
          done
          read -r -p 'Module number (0 to finish): ' answer || exit 1
          [[ $answer == 0 ]] && break
          if [[ $answer =~ ^[1-9][0-9]*$ ]] && ((10#$answer <= ${#MODULES[@]})); then
            item="${MODULES[$((10#$answer-1))]}"
            if [[ ${SELECTED[$item]} == 1 ]]; then SELECTED[$item]=0; else SELECTED[$item]=1; fi
          else warn 'Invalid module number'; fi
        done
        break;;
      3) for item in "${MODULES[@]}"; do printf ' [%s] %s\n' "$([[ ${SELECTED[$item]} == 1 ]] && printf x || printf ' ')" "$item"; done;;
      4) say 'Cancelled'; exit 0;;
      *) warn 'Choose 1, 2, 3 or 4';;
    esac
  done
  if command -v tput >/dev/null && [[ ${TERM:-dumb} != dumb ]]; then
    tput rmcup || true
    trap - EXIT
  fi
}
if [[ $MODE == interactive && -z $RESTORE ]] && ((!VERIFY_ONLY && !RESUME && !UPDATE && !REPORT && !SELF_TEST)); then interactive_menu; fi

# Backups capture file existence and mode, preserving symlinks and allowing safe removal
# of files created by this script during a restore. Only explicit recorded paths restore.
backup() {
  local path="$1" relative meta
  [[ $path == /* && $path != / && $path != *$'\n'* ]] || { fail "Unsafe backup path: $path"; return 1; }
  [[ -v SAVED[$path] ]] && return 0
  if ((DRY_RUN)); then say "Would back up $path"; return 0; fi
  relative="${path#/}"; meta="$BACKUP_DIR/index.tsv"
  if [[ -e $path || -L $path ]]; then
    mkdir -p "$BACKUP_DIR/files/$(dirname "$relative")"
    if ! cp -a -- "$path" "$BACKUP_DIR/files/$relative"; then fail "Backup failed: $path"; return 1; fi
    printf 'EXISTED\t%s\n' "$path" >> "$meta"
  else
    printf 'ABSENT\t%s\n' "$path" >> "$meta"
  fi
  SAVED[$path]=1
}
restore_backup() {
  local selected="$1" kind path relative answer
  local safety="$STATE_ROOT/restore-safety/$(date +%Y%m%d-%H%M%S)-$$"
  [[ -d $selected && -f $selected/index.tsv && -d $selected/files ]] || {
    echo "Invalid backup directory: $selected" >&2; exit 2;
  }
  [[ $(realpath -m -- "$selected") == $(realpath -m -- "$STATE_ROOT/backups")/* ||
     $(realpath -m -- "$selected") == $(realpath -m -- "$STATE_ROOT/restore-safety")/* ]] || {
    echo 'Restore path must be under the workstation backups or restore-safety directory.' >&2; exit 2;
  }
  echo "RESTORE FROM: $selected"
  while IFS=$'\t' read -r kind path; do
    [[ $kind == EXISTED || $kind == ABSENT ]] || { echo 'Invalid backup index' >&2; exit 2; }
    [[ $path == "$HOME"/* || $path == /etc/* || $path == /var/lib/extrepo/keys/librewolf.asc || $path == /usr/share/keyrings/workstation-vscodium.gpg ]] || { echo "Unexpected restore path: $path" >&2; exit 2; }
    [[ $path != *'..'* && $path != *$'\n'* ]] || { echo 'Unsafe restore path' >&2; exit 2; }
    printf '  %-8s %s\n' "$kind" "$path"
  done < "$selected/index.tsv"
  ((DRY_RUN)) && { say 'Dry-run restore: nothing changed.'; return; }
  if [[ ${XDG_CURRENT_DESKTOP:-} == *XFCE* && -n ${DBUS_SESSION_BUS_ADDRESS:-} ]]; then
    echo 'Restore must be run outside the XFCE desktop (e.g. log out and use a text TTY).' >&2
    echo 'This prevents xfconfd from immediately overwriting restored settings.' >&2
    exit 2
  fi
  read -r -p 'Type RESTORE to overwrite/remove the listed current settings: ' answer
  [[ $answer == RESTORE ]] || { say 'Cancelled.'; return; }
  command -v sudo >/dev/null || { echo 'sudo required for restoring /etc files' >&2; exit 1; }
  # Capture current state before overwriting it. A failed safety backup aborts.
  mkdir -p "$safety/files"
  : > "$safety/index.tsv"
  while IFS=$'\t' read -r kind path; do
    relative="${path#/}"
    if [[ $path == /etc/* || $path == /var/lib/extrepo/keys/librewolf.asc || $path == /usr/share/keyrings/workstation-vscodium.gpg ]]; then
      if sudo test -e "$path" || sudo test -L "$path"; then
        mkdir -p "$safety/files/$(dirname "$relative")"
        sudo cp -a -- "$path" "$safety/files/$relative" || exit 1
        printf 'EXISTED\t%s\n' "$path" >> "$safety/index.tsv"
      else printf 'ABSENT\t%s\n' "$path" >> "$safety/index.tsv"; fi
    elif [[ -e $path || -L $path ]]; then
      mkdir -p "$safety/files/$(dirname "$relative")"
      cp -a -- "$path" "$safety/files/$relative" || exit 1
      printf 'EXISTED\t%s\n' "$path" >> "$safety/index.tsv"
    else printf 'ABSENT\t%s\n' "$path" >> "$safety/index.tsv"; fi
  done < "$selected/index.tsv"
  say "Pre-restore safety copy: $safety"
  while IFS=$'\t' read -r kind path; do
    relative="${path#/}"
    if [[ $kind == EXISTED ]]; then
      if [[ $path == /etc/* || $path == /var/lib/extrepo/keys/librewolf.asc || $path == /usr/share/keyrings/workstation-vscodium.gpg ]]; then
        sudo install -d -m 755 -- "$(dirname "$path")"
        sudo cp -aT -- "$selected/files/$relative" "$path"
      else
        install -d -- "$(dirname "$path")"
        cp -aT -- "$selected/files/$relative" "$path"
      fi
    elif [[ $path == /etc/* || $path == /var/lib/extrepo/keys/librewolf.asc || $path == /usr/share/keyrings/workstation-vscodium.gpg ]]; then sudo rm -f -- "$path"
    else rm -f -- "$path"; fi
  done < "$selected/index.tsv"
  say 'Restore complete. Log out and back in; some system settings require reboot.'
}
if [[ -n $RESTORE ]]; then restore_backup "$RESTORE"; exit; fi
if ((VERIFY_ONLY)); then
  printf 'Debian %s | desktop=%s | session=%s\n' "${VERSION_ID:-?}" "$TARGET_DESKTOP" "${XDG_SESSION_TYPE:-unknown}"
  for command_name in zsh starship zoxide nmap wireshark btop fastfetch codium librewolf; do
    if command -v "$command_name" >/dev/null; then
      printf '  [OK] %s: %s\n' "$command_name" "$(command -v "$command_name")"
    elif dpkg-query -W -f='${Status}' "$command_name" 2>/dev/null | grep -qx 'install ok installed'; then
      printf '  [OK] %s: package installed\n' "$command_name"
    else printf '  [--] %s not found\n' "$command_name"; fi
  done
  for path in "$HOME/.zshrc" "$HOME/.config/starship.toml"; do
    [[ -f $path ]] && printf '  [OK] %s\n' "$path" || printf '  [--] %s\n' "$path"
  done
  if [[ $TARGET_DESKTOP == gnome ]] && command -v gsettings >/dev/null && [[ -n ${DBUS_SESSION_BUS_ADDRESS:-} ]]; then
    printf '  [GNOME] idle-delay = %s\n' "$(gsettings get org.gnome.desktop.session idle-delay 2>/dev/null || printf unavailable)"
    printf '  [GNOME] inactive AC action = %s\n' "$(gsettings get org.gnome.settings-daemon.plugins.power sleep-inactive-ac-type 2>/dev/null || printf unavailable)"
  elif [[ $TARGET_DESKTOP == xfce ]] && command -v xfconf-query >/dev/null && [[ -n ${DBUS_SESSION_BUS_ADDRESS:-} ]]; then
    printf '  [XFCE] screensaver enabled = %s\n' "$(xfconf-query -c xfce4-screensaver -p /saver/enabled 2>/dev/null || printf unavailable)"
  fi
  if command -v distrobox >/dev/null && command -v podman >/dev/null; then
    printf '  [KALI] container: '
    if podman container exists "$(kali_active_box)" 2>/dev/null; then printf 'present\n'
    else printf 'not present\n'; fi
  fi
  if command -v zsh >/dev/null && [[ -f $HOME/.zshrc ]]; then
    if zsh -n "$HOME/.zshrc"; then printf '  [OK] Zsh configuration syntax\n'
    else printf '  [FAIL] Zsh configuration syntax\n'; fi
  fi
  if command -v starship >/dev/null && [[ -f $HOME/.config/starship.toml ]]; then
    if output=$(starship prompt 2>&1 >/dev/null) && [[ -z $output ]] && output=$(starship prompt --right 2>&1 >/dev/null) && [[ -z $output ]]; then
      printf '  [OK] Starship prompt rendering\n'
    else printf '  [FAIL] Starship prompt: %s\n' "$output"; fi
  fi
  if [[ -x $HOME/.local/bin/artex-ctl ]]; then
    printf '  [ARTEX] artex-ctl present: run `artex-ctl verify` for the live stack check (images, services, worker tools, skills)\n'
  else printf '  [--] artex-ctl not installed\n'; fi
  if vm_is_guest; then
    printf '  [VM] host shares attached: %s\n' "$(vm_detect_shares | awk -F'\t' '{printf "%s(%s) ", $2, $1}' | sed 's/ $//')"
    findmnt -rn -t virtiofs,9p -o TARGET,FSTYPE 2>/dev/null | sed 's/^/  [VM] mounted: /' || true
  fi
  if command -v systemd-analyze >/dev/null; then
    systemd-analyze cat-config systemd/sleep.conf 2>/dev/null | grep -E '^Allow(Suspend|Hibernation)' || true
  fi
  exit 0
fi

say "Debian ${VERSION_ID:-unknown} workstation GUI V9.1.0 | desktop=$TARGET_DESKTOP | mode=$MODE | session=${XDG_SESSION_TYPE:-unknown}"
say "Selected: $(for name in "${MODULES[@]}"; do [[ ${SELECTED[$name]} == 1 ]] && printf '%s ' "$name"; done)"
say 'Security tools are intended only for systems you own or have permission to assess.'
say 'Disabling automatic sleep can increase power consumption. Lid-close behaviour is unchanged.'
free_root_kib="$(df -Pk / 2>/dev/null | awk 'NR==2 {print $4}')"
if [[ $free_root_kib =~ ^[0-9]+$ ]] && ((free_root_kib < 8388608)); then
  warn 'Less than 8 GiB free on /; an extensive toolkit may need considerably more. Review disk space before installation.'
fi
if [[ ${SELECTED[kali-default]} == 1 ]] && { ((!RESUME)) || [[ ! -f $RUN_DIR/completed/kali-default ]]; }; then
  # The rootless Podman graph store defaults to a filesystem beneath HOME.
  # Check before sudo/bootstrap, configuration writes, or package installs.
  kali_free_kib="$(df -Pk "$HOME" 2>/dev/null | awk 'NR==2 {print $4}')"
  if [[ ! $kali_free_kib =~ ^[0-9]+$ ]]; then
    echo 'Cannot assess free space for the Kali container. Installation stopped.' >&2
    exit 2
  fi
  required_kib=18874368
  for extra in applications security development; do
    if [[ ${SELECTED[$extra]} == 1 ]] && { ((!RESUME)) || [[ ! -f $RUN_DIR/completed/$extra ]]; }; then required_kib=$((required_kib + 4194304)); fi
  done
  required_kib=$((required_kib + 4194304))
  if ((kali_free_kib < required_kib)); then
    warn "Selected installation requires a conservative $((required_kib / 1048576)) GiB free on the home filesystem (planning allowance, not exact estimate)."
    if ((!DRY_RUN && !SELF_TEST)); then
      echo 'Nothing has been installed. Expand the VM disk or deselect kali-default and try again.' >&2
      exit 2
    fi
  fi
fi
if [[ ${SELECTED[artex]} == 1 ]] && ((ALLOW_EXTERNAL)) && { ((!RESUME)) || [[ ! -f $RUN_DIR/completed/artex ]]; }; then
  # Docker's image store lives under /var/lib/docker; the ARTEX builds (Go, Node, JDK layers) are large.
  artex_free_kib="$(df -Pk /var/lib 2>/dev/null | awk 'NR==2 {print $4}')"
  artex_required_kib=$ARTEX_MIN_FREE_KIB
  [[ ${SELECTED[kali-default]} == 1 ]] && artex_required_kib=$((artex_required_kib + 22 * 1024 * 1024))
  if [[ $artex_free_kib =~ ^[0-9]+$ ]] && ((artex_free_kib < artex_required_kib)); then
    warn "ARTEX needs about $((artex_required_kib / 1048576)) GiB free under /var/lib (have $((artex_free_kib / 1048576)) GiB)."
    if ((!DRY_RUN && !SELF_TEST)); then
      echo 'Nothing has been installed. Expand the VM disk or deselect artex (--skip artex) and try again.' >&2
      exit 2
    fi
  fi
fi
if ((DRY_RUN)); then say 'DRY RUN — no files, logs, settings, installations or repository changes.'; fi
if ((!DRY_RUN && !ASSUME_YES && !SELF_TEST)); then
  read -r -p 'Proceed with setup? [y/N] ' answer
  [[ $answer =~ ^[Yy]$ ]] || exit 0
fi
if ((!DRY_RUN && !SELF_TEST)); then
  mkdir -p "$RUN_DIR" "$BACKUP_DIR/files"
  if ((!RESUME)); then
    : > "$BACKUP_DIR/index.tsv"; : > "$MANIFEST"
    : > "$RUN_DIR/plan.tsv"
    for name in "${MODULES[@]}"; do
      [[ ${SELECTED[$name]} == 1 ]] && printf 'module\t%s\n' "$name" >> "$RUN_DIR/plan.tsv"
    done
    printf 'desktop\t%s\nexternal\t%s\nlock\t%s\ndark-mode\t%s\nsecurity-categories\t%s\n' "$TARGET_DESKTOP" "$ALLOW_EXTERNAL" "$ALLOW_LOCK_CHANGE" "$DARK_MODE" "$SECURITY_CATEGORIES" >> "$RUN_DIR/plan.tsv"
    ((UPDATE)) && printf 'operation\tupdate\n' >> "$RUN_DIR/plan.tsv"
    printf '%s\n' "$RUN_ID" > "$STATE_ROOT/latest-run"
  else
    touch "$BACKUP_DIR/index.tsv" "$MANIFEST"
    while IFS=$'\t' read -r _saved_state name; do [[ -n $name ]] && SAVED[$name]=1; done < "$BACKUP_DIR/index.tsv"
  fi
  exec > >(tee -a "$LOG") 2>&1
fi

need_sudo() {
  if ((DRY_RUN)); then return 0; fi
  if ((BOOTSTRAP_DONE)); then return 0; fi
  if command -v sudo >/dev/null; then
    if command sudo -v; then BOOTSTRAP_DONE=1; return 0; fi
  fi
  local current_user root_command consent
  current_user="$(id -un)"
  [[ $current_user =~ ^[a-z_][a-z0-9_-]*\$?$ ]] || { fail 'Unexpected username format; refusing privileged bootstrap'; return 1; }
  warn "User $current_user has no working sudo access. Debian root authentication is required."
  say "Will ensure sudo is installed and run: usermod -aG sudo $current_user"
  if [[ ! -t 0 ]]; then fail 'Root bootstrap requires a real terminal for root password entry'; return 1; fi
  if [[ $MODE != automatic ]]; then
    read -r -p 'Authorise sudo bootstrap using the root password? [y/N] ' consent
    [[ $consent =~ ^[Yy]$ ]] || { fail 'Bootstrap declined'; return 1; }
  fi
  # The password is handled by su itself; never read, echo, cache or log it.
  # Username has been strictly validated before inclusion in the root command.
  root_command="apt-get update && apt-get install -y sudo && usermod -aG sudo $current_user"
  if su --login root -c "$root_command"; then
    say 'Sudo group change saved. A fresh login is needed to activate membership.'
    say 'Log out completely, log back in, then run this same script with --resume.'
    exit 75
  fi
  fail 'Root authentication/bootstrap failed; no privilege bypass attempted'; return 1
}
# Never hide a password prompt in the graphical child process.
sudo() {
  if command sudo -n "$@"; then return 0; else return $?; fi
}
sudo_run() { if ((DRY_RUN)); then run sudo "$@"; else sudo "$@"; fi; }
start_auth_keepalive() {
  local owner=$$
  ( while kill -0 "$owner" 2>/dev/null; do
      if ! command sudo -n -v; then
        warn 'Sudo credentials expired. Reauthenticate in the original terminal and resume incomplete modules if needed.'
        break
      fi
      sleep 30
    done ) &
  AUTH_PID=$!
  trap 'kill "$AUTH_PID" 2>/dev/null || true' EXIT
}
space_guard() {
  local path available
  for path in / "$HOME"; do
    available=$(df -Pk "$path" | awk 'NR==2 {print $4}')
    if [[ ! $available =~ ^[0-9]+$ ]] || ((available < 2097152)); then
      fail "Insufficient storage on $path (minimum reserve 2 GiB). Expand storage and resume."
      return 1
    fi
  done
}

apt_update() {
  say 'Refreshing package metadata'
  need_sudo || return 1
  if ! sudo_run apt-get update; then fail 'APT update failed'; return 1; fi
  APT_REFRESHED=1
}
package_candidate() {
  local candidate
  candidate="$(apt-cache policy "$1" 2>/dev/null | awk '/^[[:space:]]*Candidate:/ {print $2; exit}')"
  [[ -n $candidate && $candidate != '(none)' ]]
}
install_packages() {
  local package installed_after=0
  local -a pending=()
  if (( !DRY_RUN && !APT_REFRESHED )); then
    if ! apt_update; then fail 'Package installation deferred because APT metadata refresh failed'; return 1; fi
  fi
  for package in "$@"; do
    if dpkg-query -W -f='${Status}' "$package" 2>/dev/null | grep -qx 'install ok installed'; then
      skip "Already installed: $package"; continue
    fi
    if ! package_candidate "$package"; then
      if ((DRY_RUN)); then skip "Not in current APT cache (availability rechecked after update): $package"
      else skip "Unavailable from configured APT sources: $package"; fi
      continue
    fi
    pending+=("$package")
  done
  ((${#pending[@]})) || return 0
  say "APT batch: ${#pending[@]} available packages"
  if ((!DRY_RUN)); then space_guard || return 1; fi
  if ((DRY_RUN)); then
    run sudo env DEBIAN_FRONTEND=noninteractive apt-get -o Dpkg::Use-Pty=0 -o Acquire::Retries=2 install -y --no-install-recommends "${pending[@]}"
    return 0
  fi
  if sudo_run env DEBIAN_FRONTEND=noninteractive apt-get -o Dpkg::Use-Pty=0 -o Acquire::Retries=2 install -y --no-install-recommends "${pending[@]}"; then
    :
  else
    warn 'APT batch failed; isolating failures with individual package attempts.'
    for package in "${pending[@]}"; do
      if dpkg-query -W -f='${Status}' "$package" 2>/dev/null | grep -qx 'install ok installed'; then continue; fi
      if ! sudo_run env DEBIAN_FRONTEND=noninteractive apt-get -o Dpkg::Use-Pty=0 -o Acquire::Retries=2 install -y --no-install-recommends "$package"; then
        fail "APT install failed: $package; manual dependency inspection needed"
      fi
    done
  fi
  for package in "${pending[@]}"; do
    if dpkg-query -W -f='${Status}' "$package" 2>/dev/null | grep -qx 'install ok installed'; then
      SUCCESS=$((SUCCESS+1)); record INSTALLED "$package" apt
    else
      fail "Package not verified after installation: $package"
      record UNVERIFIED "$package" apt
    fi
  done
}
ensure_flathub() {
  ((ALLOW_EXTERNAL)) || { manual 'External sources disabled; Flathub skipped.'; return 1; }
  if ((DRY_RUN)); then say 'Would ensure Flathub remote is configured'; return 0; fi
  command -v flatpak >/dev/null || { manual 'Flatpak not installed'; return 1; }
  if flatpak remotes --columns=name 2>/dev/null | grep -Fxq flathub; then return 0; fi
  say 'Adding official Flathub as a user-level Flatpak remote'
  if run flatpak remote-add --user --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo; then
    record REPOSITORY flathub user-flatpak
    return 0
  fi
  fail 'Could not add Flathub'; return 1
}
install_flatpak() {
  local app_id="$1"
  if ((!DRY_RUN)) && flatpak info "$app_id" >/dev/null 2>&1; then skip "Already installed Flatpak: $app_id"; return; fi
  say "Installing Flatpak: $app_id"
  if ((!DRY_RUN)); then space_guard || return 1; fi
  if run flatpak install --user -y --noninteractive flathub "$app_id"; then
    if ((DRY_RUN)); then say "Would install Flatpak: $app_id"
    elif flatpak info "$app_id" >/dev/null 2>&1; then
      SUCCESS=$((SUCCESS+1)); record INSTALLED "$app_id" flatpak
    else fail "Flatpak did not verify after install: $app_id"; fi
  else fail "Flatpak installation failed: $app_id"; fi
}
install_pipx() {
  local app="$1"
  ((ALLOW_EXTERNAL)) || { skip "External Python tool disabled: $app"; return; }
  command -v pipx >/dev/null || { manual "pipx unavailable for $app"; return; }
  if ((!DRY_RUN)) && pipx list --short 2>/dev/null | grep -Eq "^${app}[[:space:]]"; then skip "pipx already installed: $app"; return; fi
  if run pipx install "$app"; then
    if ((DRY_RUN)); then say "Would pipx install: $app"
    else SUCCESS=$((SUCCESS+1)); record INSTALLED "$app" pipx; fi
  else fail "pipx install failed: $app"; fi
}
# Write config atomically from stdin. Reads input even during dry run, but touches nothing.
put() {
  local dest="$1" mode="$2" content tmp
  content="$(</dev/stdin)" # preserves all content except final newlines; add one below
  content+=$'\n'
  if [[ -f $dest ]] && [[ $(<"$dest") == "${content%$'\n'}" ]]; then skip "Unchanged: $dest"; return; fi
  if ((DRY_RUN)); then say "Would write $dest"; return; fi
  backup "$dest" || return 1
  mkdir -p "$(dirname "$dest")"
  tmp="$(mktemp "$(dirname "$dest")/.workstation.XXXXXXXX")"
  printf '%s' "$content" > "$tmp"
  chmod "$mode" "$tmp"
  mv -f -- "$tmp" "$dest"
  record CONFIG "$dest"
}
put_root() {
  local dest="$1" mode="$2" content tmp
  content="$(</dev/stdin)"; content+=$'\n'
  if ((DRY_RUN)); then say "Would write system config $dest"; return; fi
  if sudo test -f "$dest" && printf '%s' "$content" | sudo cmp -s - "$dest"; then skip "Unchanged: $dest"; return; fi
  backup_root "$dest" || return 1
  sudo install -d -m 755 "$(dirname "$dest")"
  tmp="$(sudo mktemp "$(dirname "$dest")/.workstation.XXXXXXXX")"
  printf '%s' "$content" | sudo tee "$tmp" >/dev/null
  sudo chmod "$mode" "$tmp"
  sudo mv -f -- "$tmp" "$dest"
  record SYSTEM_CONFIG "$dest"
}
# Change a single INI key while retaining unrelated sections and preferences.
# This is deliberately limited to ordinary GTK/XFCE INI files.
ini_set() {
  local file="$1" section="$2" key="$3" value="$4"
  [[ $section =~ ^[A-Za-z0-9_-]+$ && $key =~ ^[A-Za-z0-9_-]+$ ]] || return 2
  put "$file" 644 < <(awk -v section="$section" -v key="$key" -v value="$value" '
    BEGIN { active=0; found=0; section_found=0 }
    /^\[[^]]+\][[:space:]]*$/ {
      if (active && !found) print key "=" value
      active=($0 == "[" section "]")
      if (active) section_found=1
      print; next
    }
    {
      if (active && $0 ~ "^[[:space:]]*" key "[[:space:]]*=") {
        print key "=" value; found=1
      } else print
    }
    END {
      if (active && !found) print key "=" value
      if (!section_found) { print "[" section "]"; print key "=" value }
    }
  ' "$(if [[ -f $file ]]; then printf '%s' "$file"; else printf /dev/null; fi)")
}
managed_css() {
  local file="$1" previous='' addition
  addition="$(</dev/stdin)"
  if [[ -f $file ]]; then
    previous="$(awk '
      /\/\* BEGIN WORKSTATION V[34] \*\// {inside=1; next}
      /\/\* END WORKSTATION V[34] \*\// {inside=0; next}
      !inside {print}
    ' "$file")"
  fi
  put "$file" 644 <<< "$(printf '%s\n/* BEGIN WORKSTATION V4 */\n%s\n/* END WORKSTATION V4 */\n' "$previous" "$addition")"
}
backup_root() {
  local path="$1" relative="${1#/}"
  [[ -v SAVED[$path] ]] && return 0
  if ((DRY_RUN)); then say "Would back up $path"; return; fi
  if sudo test -e "$path"; then
    mkdir -p "$BACKUP_DIR/files/$(dirname "$relative")"
    sudo cp -a -- "$path" "$BACKUP_DIR/files/$relative" || { fail "Cannot back up $path"; return 1; }
    printf 'EXISTED\t%s\n' "$path" >> "$BACKUP_DIR/index.tsv"
  else printf 'ABSENT\t%s\n' "$path" >> "$BACKUP_DIR/index.tsv"; fi
  SAVED[$path]=1
}
xfset() {
  local channel="$1" path="$2" type="$3" value="$4"
  if ((DRY_RUN)); then say "Would xfconf $channel $path = $value"; return; fi
  if [[ -z ${DBUS_SESSION_BUS_ADDRESS:-} ]] || ! command -v xfconf-query >/dev/null; then
    manual "Apply XFCE setting after graphical login: $channel $path = $value"; return
  fi
  if [[ $(xfconf-query -c "$channel" -p "$path" 2>/dev/null || true) == "$value" ]]; then
    skip "XFCE setting already correct: $channel:$path"; return
  fi
  backup "$HOME/.config/xfce4/xfconf/xfce-perchannel-xml/$channel.xml" || return 1
  if xfconf-query -c "$channel" -p "$path" -s "$value" 2>/dev/null ||
     xfconf-query -c "$channel" -p "$path" --create -t "$type" -s "$value" 2>/dev/null; then
    record XFCONF "$channel:$path" "$value"
  else fail "XFCE setting failed: $channel:$path"; fi
}
module() {
  [[ ${SELECTED[$1]} == 1 ]] || return 1
  if ((RESUME)) && [[ -f $RUN_DIR/completed/$1 ]]; then
    MODULE_INDEX=$((MODULE_INDEX+1))
    say "Already completed in previous run: $1"; return 1
  fi
  if ((!DRY_RUN)); then space_guard || exit 1; fi
  MODULE_INDEX=$((MODULE_INDEX+1))
  MODULE_FAILURE_START=$FAILED
  local total=0 item
  for item in "${MODULES[@]}"; do [[ ${SELECTED[$item]} == 1 ]] && total=$((total+1)); done
  say "===== MODULE $MODULE_INDEX/$total: $1 ====="
  if [[ $MODE == interactive ]] && (( !DRY_RUN )) && command -v whiptail >/dev/null && [[ -t 1 ]]; then
    whiptail --title 'WORKSTATION 5.4' --infobox "Starting module: $1\nProgress: $MODULE_INDEX / $total" 10 55 || true
  fi
  record MODULE "$1"
}
mark_complete() {
  ((DRY_RUN)) && return 0
  if ((FAILED > MODULE_FAILURE_START)); then
    record INCOMPLETE "$1" "retry with --resume"
    warn "Module $1 had failed operations; checkpoint withheld for resume."
    return 0
  fi
  mkdir -p "$RUN_DIR/completed"
  : > "$RUN_DIR/completed/$1"
  record COMPLETE "$1"
}

if ((SELF_TEST)); then
  echo 'Workstation GUI V9.1.0 self-test (only disposable local fixtures are modified)'
  bash -n "$0" "$ENGINE_DIR"/modules/*.sh || exit 1
  echo '[PASS] Bash syntax'
  if command -v shellcheck >/dev/null; then
    shellcheck -S warning "$0" || exit 1
    echo '[PASS] ShellCheck'
  else echo '[SKIP] ShellCheck unavailable'; fi
  if command -v shfmt >/dev/null; then
    shfmt -d "$0" | head -35 || true
    echo '[INFO] shfmt suggestions inspected above'
  else echo '[SKIP] shfmt unavailable'; fi
  if bash "$0" --automatic --dry-run --only zsh,power >/dev/null &&
     bash "$0" --automatic --verify >/dev/null &&
     ! bash "$0" --automatic --dry-run --only not-a-module >/dev/null 2>&1; then
    echo '[PASS] dry-run, verify and invalid-module handling'
  else echo '[FAIL] smoke tests'; exit 1; fi
  (
    fixture="$(mktemp -d)" || exit 1
    trap 'rm -r -- "$fixture"' EXIT
    HOME="$fixture/home"; STATE_ROOT="$fixture/state"
    RUN_DIR="$STATE_ROOT/runs/test"; BACKUP_DIR="$STATE_ROOT/backups/test"
    MANIFEST="$RUN_DIR/manifest.tsv"; DRY_RUN=0
    mkdir -p "$HOME" "$RUN_DIR" "$BACKUP_DIR/files"
    : > "$MANIFEST"; : > "$BACKUP_DIR/index.tsv"
    printf 'original\n' > "$HOME/settings.ini"
    put "$HOME/settings.ini" 644 <<'NEW'
modified
NEW
    [[ $(<"$HOME/settings.ini") == modified ]] || exit 1
    [[ $(<"$BACKUP_DIR/files/${HOME#/}/settings.ini") == original ]] || exit 1
    ini_set "$HOME/preferences.ini" Settings example correct
    ini_set "$HOME/preferences.ini" Settings another retained
    grep -Fqx 'example=correct' "$HOME/preferences.ini" || exit 1
    grep -Fqx 'another=retained' "$HOME/preferences.ini" || exit 1
    # Mock sudo for a restore containing only paths inside this disposable HOME.
    sudo() { "$@"; }
    unset XDG_CURRENT_DESKTOP DBUS_SESSION_BUS_ADDRESS
    restore_backup "$BACKUP_DIR" <<< RESTORE
    [[ $(<"$HOME/settings.ini") == original ]] || exit 1
    [[ ! -e $HOME/preferences.ini ]] || exit 1
    # Resume plan parsing must be read-only during a dry-run.
    test_id=20261129-000000-123
    mkdir -p "$fixture/xdg/debian-workstation/runs/$test_id"
    printf '%s\n' "$test_id" > "$fixture/xdg/debian-workstation/latest-run"
    printf 'module\tpower\nexternal\t0\nlock\t0\n' > "$fixture/xdg/debian-workstation/runs/$test_id/plan.tsv"
    resume_output="$(env XDG_STATE_HOME="$fixture/xdg" bash "$0" --resume --dry-run)"
    [[ $resume_output == *'Selected: power'* ]]
    MODULE_FAILURE_START=0; FAILED=1
    mark_complete checkpoint-fixture
    [[ ! -e $RUN_DIR/completed/checkpoint-fixture ]] || exit 1
    FAILED=1; MODULE_FAILURE_START=1
    mark_complete checkpoint-fixture
    [[ -f $RUN_DIR/completed/checkpoint-fixture ]] || exit 1
  ) && echo '[PASS] atomic configuration, INI merge, backup and restore fixture' || {
    echo '[FAIL] fixture-based configuration and recovery tests'; exit 1;
  }
  echo '[PASS] saved plan resume parsing'
  echo '[NOTE] Root bootstrap, actual package installs and graphical settings still require a Debian VM test.'
  exit 0
fi

# All mutations need administrative access; this also handles modules selected
# without "base". During dry-run this does not authenticate or change groups.
if ((!DRY_RUN)); then need_sudo || { fail 'Administrative privilege preflight failed'; exit 1; }; start_auth_keepalive; fi

if ((UPDATE)); then
  say '===== Updating installed applications ====='
  if apt_update && sudo_run env DEBIAN_FRONTEND=noninteractive apt-get upgrade -y; then
    record UPDATED apt; else fail 'APT upgrade failed'; fi
  if command -v flatpak >/dev/null; then
    if run flatpak update --user -y --noninteractive; then record UPDATED flatpak
    else fail 'Flatpak update failed'; fi
  fi
  if command -v pipx >/dev/null; then
    if run pipx upgrade-all; then record UPDATED pipx
    else fail 'pipx upgrade-all failed'; fi
  fi
  say "Update log: $LOG"
  ((FAILED == 0)) || exit 1
  exit 0
fi

for module_script in "$ENGINE_DIR"/modules/*.sh; do
  # Source in numbered order so modules share the run manifest and checkpoint state.
  source "$module_script"
done

say '===== FINAL SUMMARY ====='
say "Successful package installs: $SUCCESS | failures: $FAILED | skipped: $SKIPPED"
if ((DRY_RUN)); then say 'Dry run complete: no changes made.'; exit 0; fi
say 'Manual actions and unavailable packages are recorded in the manifest.'
if [[ -s $MANIFEST ]]; then
  say 'Installation manifest summary:'
  awk -F '\t' '{count[$1]++} END {for (type in count) printf "  %-15s %d\n", type, count[type]}' "$MANIFEST" | sort
  say 'Selected follow-up items:'
  # An "unavailable from APT" note is dropped when the same tool was provided another way
  # (pipx, an upstream release or the Kali container).
  awk -F '\t' 'NR==FNR { if ($1=="INSTALLED" || $1=="AVAILABLE") have[$2]=1; next }
    $1=="MANUAL" || ($1=="SKIPPED" && $2 ~ /^Unavailable/) {
      name=$2; sub(/^Unavailable from configured APT sources: /, "", name); if (name in have) next
      print "  - " $2; if (++n==12) exit }' "$MANIFEST" "$MANIFEST"
fi
say "Log: $LOG"
say "Manifest: $MANIFEST"
say "Backup: $BACKUP_DIR"
say "Restore: $0 --restore '$BACKUP_DIR'"
say "Verify: $0 --verify"
if ((DARK_MODE)); then say 'Verify the login shell and power settings after logging back in. Dark mode was applied at your request (opt-in).'
else say 'Verify the login shell and power settings after logging back in. Desktop appearance is untouched.'; fi
if [[ ${SELECTED[artex]} == 1 ]]; then say "ARTEX: run 'artex-ctl verify' for a live check, 'artex-ctl setup-token' for the first-run token."; fi
say 'No reboot, screen-lock removal (unless opted in), Kali repo mixing, or lid-close override performed.'
((FAILED == 0)) || exit 1
