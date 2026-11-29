#!/usr/bin/env bash
# Debian 13 XFCE Security Workstation — version 4.0
# Run as a normal user. Review before executing; never run the whole file with sudo.
set -Eeuo pipefail
umask 077

readonly MODULES=(base desktop power appearance zsh applications security development backups)
DRY_RUN=0; ASSUME_YES=0; RESTORE=''; ONLY=''; SKIP=''; ALLOW_LOCK_CHANGE=0
MODE=''; VERIFY_ONLY=0; LIST_BACKUPS=0; ALLOW_EXTERNAL=1
RESUME=0; REPAIR=0; UPDATE=0; REPORT=0; SELF_TEST=0; THEME=cinematic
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
Debian 13 XFCE security workstation setup — v4
  --automatic         Full, unattended selection of all modules (sudo may prompt)
  --interactive       Interactive text menu to select installation modules
  --resume            Continue the latest interrupted installation
  --repair            Idempotently repair the selected modules (all by default)
  --update            Update APT, Flatpak and pipx applications (no config changes)
  --report            Show recent setup runs and installation totals
  --self-test         Run non-destructive checks; syntax and optional ShellCheck
  --theme NAME        cinematic, terminal, or minimal (default cinematic)
  --dry-run           Print planned changes; creates no files or logs
  --only NAMES        Only these modules (comma separated)
  --skip NAMES        Skip these modules
  --yes               Skip initial confirmation (not restore confirmation)
  --restore PATH      Restore a backup directory from an earlier run (interactive)
  --list-backups      List previous configuration backup sets
  --verify            Check live installation without making any changes
  --no-external       Do not add LibreWolf/Flathub sources or install their apps
  --disable-idle-lock Also disable automatic XFCE screen locking (less secure)
  --help              Print this help
Modules: base,desktop,power,appearance,zsh,applications,security,development,backups
Default: interactive when a terminal is attached; automatic otherwise.
Interactive mode prefers whiptail when available, with a Bash menu fallback.
Use --automatic --dry-run to preview a full unattended installation.
Use --interactive --only power,appearance to preselect modules.
Automatic mode does not require --yes; only sudo authentication may prompt.
Backups are in ~/.local/state/debian-workstation/backups/.
HELP
}
while (($#)); do
  case "$1" in
    --dry-run) DRY_RUN=1;;
    --yes) ASSUME_YES=1;;
    --automatic) MODE=automatic; ASSUME_YES=1;;
    --interactive) MODE=interactive;;
    --resume) RESUME=1; MODE=automatic; ASSUME_YES=1;;
    --repair) REPAIR=1;;
    --update) UPDATE=1; MODE=automatic; ASSUME_YES=1;;
    --report) REPORT=1;;
    --self-test) SELF_TEST=1;;
    --theme) shift; (($#)) || { echo 'Missing theme name' >&2; exit 2; }; THEME="$1";;
    --verify) VERIFY_ONLY=1;;
    --list-backups) LIST_BACKUPS=1;;
    --no-external) ALLOW_EXTERNAL=0;;
    --disable-idle-lock) ALLOW_LOCK_CHANGE=1;;
    --only|--skip|--restore)
      flag="$1"; shift; (($#)) || { echo "Missing value for $flag" >&2; exit 2; }
      case "$flag" in --only) ONLY="$1";; --skip) SKIP="$1";; --restore) RESTORE="$1";; esac;;
    --help|-h) usage; exit 0;;
    *) echo "Unknown option: $1" >&2; usage; exit 2;;
  esac
  shift
done
case "$THEME" in cinematic|terminal|minimal) ;; *) echo "Unknown theme: $THEME" >&2; exit 2;; esac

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
[[ ${VERSION_ID:-} == 13 ]] || warn "Target is Debian 13; detected ${VERSION_ID:-unknown}."
command -v apt-get >/dev/null || { echo 'APT is required.' >&2; exit 1; }
[[ -d "$HOME" && -w "$HOME" ]] || { echo 'HOME must be writable.' >&2; exit 1; }
if [[ -z $MODE ]]; then
  if [[ -t 0 ]]; then MODE=interactive; else MODE=automatic; fi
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
      theme) case "$value" in cinematic|terminal|minimal) THEME="$value";; *) exit 2;; esac;;
      external) [[ $value == 0 || $value == 1 ]] || exit 2; ALLOW_EXTERNAL="$value";;
      lock) [[ $value == 0 || $value == 1 ]] || exit 2; ALLOW_LOCK_CHANGE="$value";;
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
  local choice item idx current answer chosen theme_answer
  local -a options=()
  if command -v whiptail >/dev/null && [[ -t 1 ]]; then
    choice="$(whiptail --title 'DEBIAN WORKSTATION 4.0' \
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
    theme_answer="$(whiptail --title 'APPEARANCE' --menu 'Choose a theme profile' 17 70 4 \
      cinematic 'Charcoal / red / green' terminal 'Near-black / green' minimal 'Charcoal / blue' \
      3>&1 1>&2 2>&3)" || exit 0
    THEME="$theme_answer"
    whiptail --title 'INSTALLATION PLAN' --yesno "Selected theme: $THEME. Continue?" 10 65 || exit 0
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
    printf '║    DEBIAN SECURITY WORKSTATION — VERSION 4.0   ║\n'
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
  printf 'Theme: 1) cinematic  2) terminal  3) minimal\n'
  read -r -p 'Select theme [1]: ' theme_answer || exit 1
  case "$theme_answer" in 2) THEME=terminal;; 3) THEME=minimal;; *) THEME=cinematic;; esac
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
  SAVED[$path]=1
  if ((DRY_RUN)); then say "Would back up $path"; return 0; fi
  relative="${path#/}"; meta="$BACKUP_DIR/index.tsv"
  if [[ -e $path || -L $path ]]; then
    mkdir -p "$BACKUP_DIR/files/$(dirname "$relative")"
    if ! cp -a -- "$path" "$BACKUP_DIR/files/$relative"; then fail "Backup failed: $path"; return 1; fi
    printf 'EXISTED\t%s\n' "$path" >> "$meta"
  else
    printf 'ABSENT\t%s\n' "$path" >> "$meta"
  fi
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
    [[ $path == "$HOME"/* || $path == /etc/* || $path == /var/lib/extrepo/keys/librewolf.asc ]] || { echo "Unexpected restore path: $path" >&2; exit 2; }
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
    if [[ $path == /etc/* || $path == /var/lib/extrepo/keys/librewolf.asc ]]; then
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
      if [[ $path == /etc/* || $path == /var/lib/extrepo/keys/librewolf.asc ]]; then
        sudo install -d -m 755 -- "$(dirname "$path")"
        sudo cp -aT -- "$selected/files/$relative" "$path"
      else
        install -d -- "$(dirname "$path")"
        cp -aT -- "$selected/files/$relative" "$path"
      fi
    elif [[ $path == /etc/* || $path == /var/lib/extrepo/keys/librewolf.asc ]]; then sudo rm -f -- "$path"
    else rm -f -- "$path"; fi
  done < "$selected/index.tsv"
  say 'Restore complete. Log out and back in; some system settings require reboot.'
}
if [[ -n $RESTORE ]]; then restore_backup "$RESTORE"; exit; fi
if ((VERIFY_ONLY)); then
  printf 'Debian %s | desktop=%s | session=%s\n' "${VERSION_ID:-?}" "${XDG_CURRENT_DESKTOP:-unknown}" "${XDG_SESSION_TYPE:-unknown}"
  for command_name in zsh starship zoxide nmap wireshark btop fastfetch codium librewolf; do
    if command -v "$command_name" >/dev/null; then
      printf '  [OK] %s: %s\n' "$command_name" "$(command -v "$command_name")"
    elif dpkg-query -W -f='${Status}' "$command_name" 2>/dev/null | grep -qx 'install ok installed'; then
      printf '  [OK] %s: package installed\n' "$command_name"
    else printf '  [--] %s not found\n' "$command_name"; fi
  done
  for path in "$HOME/.zshrc" "$HOME/.config/starship.toml" "$HOME/.local/share/backgrounds/security-workstation.svg"; do
    [[ -f $path ]] && printf '  [OK] %s\n' "$path" || printf '  [--] %s\n' "$path"
  done
  if command -v xfconf-query >/dev/null && [[ -n ${DBUS_SESSION_BUS_ADDRESS:-} ]]; then
    for setting in /Net/ThemeName /Net/IconThemeName; do
      printf '  [XFCE] %s = %s\n' "$setting" "$(xfconf-query -c xsettings -p "$setting" 2>/dev/null || printf unavailable)"
    done
  else printf '  [--] Cannot check live XFCE settings without a graphical session\n'; fi
  if command -v zsh >/dev/null && [[ -f $HOME/.zshrc ]]; then
    if zsh -n "$HOME/.zshrc"; then printf '  [OK] Zsh configuration syntax\n'
    else printf '  [FAIL] Zsh configuration syntax\n'; fi
  fi
  if command -v systemd-analyze >/dev/null; then
    systemd-analyze cat-config systemd/sleep.conf 2>/dev/null | grep -E '^Allow(Suspend|Hibernation)' || true
  fi
  exit 0
fi

say "Debian ${VERSION_ID:-unknown} XFCE workstation 4.0 | mode=$MODE | theme=$THEME | session=${XDG_SESSION_TYPE:-unknown}"
say "Selected: $(for name in "${MODULES[@]}"; do [[ ${SELECTED[$name]} == 1 ]] && printf '%s ' "$name"; done)"
say 'Security tools are intended only for systems you own or have permission to assess.'
say 'Disabling automatic sleep can increase power consumption. Lid-close behaviour is unchanged.'
free_root_kib="$(df -Pk / 2>/dev/null | awk 'NR==2 {print $4}')"
if [[ $free_root_kib =~ ^[0-9]+$ ]] && ((free_root_kib < 8388608)); then
  warn 'Less than 8 GiB free on /; an extensive toolkit may need considerably more. Review disk space before installation.'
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
    printf 'theme\t%s\nexternal\t%s\nlock\t%s\n' "$THEME" "$ALLOW_EXTERNAL" "$ALLOW_LOCK_CHANGE" >> "$RUN_DIR/plan.tsv"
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
    if sudo -v; then BOOTSTRAP_DONE=1; return 0; fi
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
sudo_run() { if ((DRY_RUN)); then run sudo "$@"; else sudo "$@"; fi; }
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
  if ((DRY_RUN)); then
    run sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${pending[@]}"
    return 0
  fi
  if sudo_run env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${pending[@]}"; then
    :
  else
    warn 'APT batch failed; isolating failures with individual package attempts.'
    for package in "${pending[@]}"; do
      if dpkg-query -W -f='${Status}' "$package" 2>/dev/null | grep -qx 'install ok installed'; then continue; fi
      if ! sudo_run env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "$package"; then
        fail "APT install failed: $package; manual dependency inspection needed"
      fi
    done
  fi
  for package in "${pending[@]}"; do
    if dpkg-query -W -f='${Status}' "$package" 2>/dev/null | grep -qx 'install ok installed'; then
      SUCCESS=$((SUCCESS+1)); record INSTALLED "$package" apt
    else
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
  SAVED[$path]=1
  if ((DRY_RUN)); then say "Would back up $path"; return; fi
  if sudo test -e "$path"; then
    mkdir -p "$BACKUP_DIR/files/$(dirname "$relative")"
    sudo cp -a -- "$path" "$BACKUP_DIR/files/$relative" || { fail "Cannot back up $path"; return 1; }
    printf 'EXISTED\t%s\n' "$path" >> "$BACKUP_DIR/index.tsv"
  else printf 'ABSENT\t%s\n' "$path" >> "$BACKUP_DIR/index.tsv"; fi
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
    say "Already completed in previous run: $1"; return 1
  fi
  MODULE_INDEX=$((MODULE_INDEX+1))
  local total=0 item
  for item in "${MODULES[@]}"; do [[ ${SELECTED[$item]} == 1 ]] && total=$((total+1)); done
  say "===== MODULE $MODULE_INDEX/$total: $1 ====="
  if [[ $MODE == interactive ]] && (( !DRY_RUN )) && command -v whiptail >/dev/null && [[ -t 1 ]]; then
    whiptail --title 'WORKSTATION 4.0' --infobox "Starting module: $1\nProgress: $MODULE_INDEX / $total" 10 55 || true
  fi
  record MODULE "$1"
}
mark_complete() {
  ((DRY_RUN)) && return 0
  mkdir -p "$RUN_DIR/completed"
  : > "$RUN_DIR/completed/$1"
  record COMPLETE "$1"
}

if ((SELF_TEST)); then
  echo 'Workstation v4 self-test (only disposable local fixtures are modified)'
  bash -n "$0" || exit 1
  echo '[PASS] Bash syntax'
  if command -v shellcheck >/dev/null; then
    shellcheck -S warning "$0" || exit 1
    echo '[PASS] ShellCheck'
  else echo '[SKIP] ShellCheck unavailable'; fi
  if command -v shfmt >/dev/null; then
    shfmt -d "$0" | head -35 || true
    echo '[INFO] shfmt suggestions inspected above'
  else echo '[SKIP] shfmt unavailable'; fi
  if bash "$0" --automatic --dry-run --only zsh,appearance >/dev/null &&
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
    printf 'module\tappearance\ntheme\tminimal\nexternal\t0\nlock\t0\n' > "$fixture/xdg/debian-workstation/runs/$test_id/plan.tsv"
    resume_output="$(env XDG_STATE_HOME="$fixture/xdg" bash "$0" --resume --dry-run)"
    [[ $resume_output == *'Selected: appearance'* ]]
  ) && echo '[PASS] atomic configuration, INI merge, backup and restore fixture' || {
    echo '[FAIL] fixture-based configuration and recovery tests'; exit 1;
  }
  echo '[PASS] saved plan resume parsing'
  echo '[NOTE] Root bootstrap, actual package installs and graphical settings still require a Debian VM test.'
  exit 0
fi

# All mutations need administrative access; this also handles modules selected
# without "base". During dry-run this does not authenticate or change groups.
if ((!DRY_RUN)); then need_sudo || { fail 'Administrative privilege preflight failed'; exit 1; }; fi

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

if module base; then
  if need_sudo && apt_update; then
    install_packages ca-certificates curl wget gnupg sudo whiptail extrepo xfconf x11-xserver-utils flatpak
  fi
  mark_complete base
fi
if module desktop; then
  install_packages xfce4 xfce4-power-manager xfce4-terminal xfce4-screensaver xfce4-settings \
    arc-theme papirus-icon-theme fonts-firacode fonts-noto-core fonts-noto-color-emoji \
    adwaita-icon-theme thunar-archive-plugin file-roller ristretto
  mark_complete desktop
fi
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
  # Screensaver and lock integration varies: do not alter either without consent.
  manual 'XFCE screensaver may still blank the display; its enabled state is left unchanged to preserve automatic lock security.'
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

if module appearance; then
  install_packages arc-theme papirus-icon-theme fonts-firacode fonts-noto-core xfce4-terminal xfce4-settings
  case "$THEME" in
    terminal) theme_bg='#090B0D'; theme_secondary='#101619'; theme_accent='#21D4A3'; theme_green='#21D4A3'; theme_menu='#135D4D';;
    minimal) theme_bg='#13151C'; theme_secondary='#242936'; theme_accent='#8494B7'; theme_green='#A7BDD7'; theme_menu='#46556D';;
    *) theme_bg='#101218'; theme_secondary='#191D26'; theme_accent='#B52B40'; theme_green='#48D597'; theme_menu='#823044';;
  esac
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
  xfset xsettings /Net/ThemeName string Arc-Dark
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
  ini_set "$HOME/.config/gtk-3.0/settings.ini" Settings gtk-theme-name Arc-Dark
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
  ini_set "$HOME/.config/xfce4/terminal/terminalrc" Configuration ColorForeground '#D8DEE9'
  ini_set "$HOME/.config/xfce4/terminal/terminalrc" Configuration ColorBackground "$theme_bg"
  ini_set "$HOME/.config/xfce4/terminal/terminalrc" Configuration ColorCursor "$theme_green"
  ini_set "$HOME/.config/xfce4/terminal/terminalrc" Configuration ColorPalette '#101218;#B52B40;#48D597;#C4A35A;#6387BD;#A678B0;#4DA7A0;#D8DEE9;#8993A4;#D95166;#6BF4B2;#E8C374;#7CA8E4;#C898D0;#70D7D0;#FFFFFF'
  ini_set "$HOME/.config/xfce4/terminal/terminalrc" Configuration ColorUseTheme FALSE
  manual 'XFCE panel layout remains yours; GTK4/libadwaita apps may ignore Arc-Dark. Existing INI preferences are preserved.'
  mark_complete appearance
fi

if module zsh; then
  install_packages zsh zsh-autosuggestions zsh-syntax-highlighting starship zoxide fzf direnv atuin tealdeer thefuck
  put "$HOME/.zshrc" 600 <<EOF
# Debian Security Workstation — preserves original vi editing and arrow history search
HISTFILE=~/.histfile
HISTSIZE=50000
SAVEHIST=50000
setopt nomatch notify
unsetopt autocd beep extendedglob
bindkey -v
zstyle :compinstall filename '$HOME/.zshrc'
autoload -Uz compinit
compinit
if (( \$+commands[starship] )); then eval "\$(starship init zsh)"; fi
if (( \$+commands[zoxide] )); then eval "\$(zoxide init zsh)"; fi
[[ -r /usr/share/zsh-autosuggestions/zsh-autosuggestions.zsh ]] && source /usr/share/zsh-autosuggestions/zsh-autosuggestions.zsh
autoload -Uz up-line-or-beginning-search down-line-or-beginning-search
zle -N up-line-or-beginning-search
zle -N down-line-or-beginning-search
bindkey '^[[A' up-line-or-beginning-search
bindkey '^[[B' down-line-or-beginning-search
bindkey -M emacs \$'\\eOA' up-line-or-beginning-search
bindkey -M emacs \$'\\e[A' up-line-or-beginning-search
bindkey -M emacs \$'\\eOB' down-line-or-beginning-search
bindkey -M emacs \$'\\e[B' down-line-or-beginning-search
bindkey -M viins \$'\\eOA' up-line-or-beginning-search
bindkey -M viins \$'\\e[A' up-line-or-beginning-search
bindkey -M viins \$'\\eOB' down-line-or-beginning-search
bindkey -M viins \$'\\e[B' down-line-or-beginning-search
alias myports='ss -tulpen'
alias listen='sudo tcpdump -i any'
alias scanme='nmap -sV -sC'
alias bat='batcat'
if (( \$+commands[direnv] )); then eval "\$(direnv hook zsh)"; fi
if (( \$+commands[atuin] )); then
  if atuin init zsh --help 2>&1 | grep -q -- '--disable-up-arrow'; then
    eval "\$(atuin init zsh --disable-up-arrow)"
  fi
fi
# fzf's optional widgets are not activated automatically: the original
# custom prefix-history arrows must remain untouched.
# Keep syntax highlighting LAST after every widget and binding.
[[ -r /usr/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh ]] && source /usr/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh
EOF
  put "$HOME/.config/starship.toml" 644 <<'EOF'
add_newline = true
format = "[┌](bold red)$username$hostname$directory$git_branch$git_status\n[└](bold red)$character"
[username]
show_always = true
style_user = "bold green"
[hostname]
ssh_only = false
style = "bold green"
[directory]
style = "bold cyan"
[git_branch]
symbol = " "
[character]
success_symbol = "[❯](bold green)"
error_symbol = "[❯](bold red)"
vimcmd_symbol = "[❮](bold cyan)"
EOF
  if command -v zsh >/dev/null; then
    zshpath="$(command -v zsh)"
    if grep -Fxq "$zshpath" /etc/shells; then
      if [[ $(getent passwd "$(id -un)" | cut -d: -f7) != "$zshpath" ]]; then
        if ((DRY_RUN)); then say "Would change login shell to $zshpath";
        elif [[ $MODE == automatic ]]; then
          if ! sudo usermod -s "$zshpath" "$(id -un)"; then manual "Change login shell manually: chsh -s $zshpath"; fi
        elif ! chsh -s "$zshpath"; then manual "Change login shell manually: chsh -s $zshpath"; fi
      fi
    else manual "zsh missing from /etc/shells; login shell unchanged"; fi
  else manual 'Install zsh, then set it as login shell.'; fi
  manual 'Log out and back in to activate Zsh as login shell.'
  mark_complete zsh
fi

if module applications; then
  install_packages extrepo flatpak ca-certificates
  install_packages bleachbit flameshot keepassxc timeshift btop fastfetch tmux fzf ripgrep bat \
    eza tree ncdu jq yq htop file-roller p7zip-full zip unzip xz-utils
  if dpkg-query -W -f='${Status}' librewolf 2>/dev/null | grep -qx 'install ok installed'; then
    skip 'LibreWolf already installed'
  elif ((!ALLOW_EXTERNAL)); then skip 'LibreWolf external repository disabled'
  elif ! command -v extrepo >/dev/null; then
    manual 'Install extrepo and enable LibreWolf using https://librewolf.net/installation/debian/'
  else
    # Official LibreWolf instruction: extrepo enable, extrepo update, apt update, apt install.
    # Never blindly modify or remove an existing manually configured LibreWolf source.
    if [[ -f /etc/apt/sources.list.d/extrepo_librewolf.sources ]]; then
      say 'Existing LibreWolf extrepo source detected'
    elif ((DRY_RUN)); then say 'Would enable LibreWolf using extrepo';
    else
      backup_root /etc/apt/sources.list.d/extrepo_librewolf.sources
      if ! sudo extrepo enable librewolf; then fail 'Cannot enable LibreWolf extrepo'; fi
    fi
    backup_root /etc/apt/sources.list.d/extrepo_librewolf.sources
    backup_root /var/lib/extrepo/keys/librewolf.asc
    if sudo_run extrepo update librewolf && apt_update; then install_packages librewolf;
    else fail 'LibreWolf repository refresh failed'; fi
  fi
  manual 'Timeshift installed if available; choose its storage destination/schedule yourself. Same-disk snapshots are not external backups.'
  mark_complete applications
fi

security_group() {
  local category="$1"; shift
  say "Security catalogue: $category (${#@} package candidates, Debian APT)"
  record CATALOGUE "$category" "${#@} Debian APT candidates"
  install_packages "$@"
}
if module security; then
  # Deliberately install only individually available Debian packages; no Kali repositories.
  security_group reconnaissance nmap masscan amass theharvester dnsrecon netdiscover \
    wireshark tshark tcpdump arp-scan whois dnsutils traceroute mtr-tiny netcat-openbsd socat dnsenum
  security_group web sqlmap nikto gobuster ffuf dirb wfuzz whatweb
  security_group passwords hydra john hashcat cewl crunch seclists
  security_group forensics sleuthkit autopsy yara foremost binwalk libimage-exiftool testdisk volatility3
  security_group reverse-engineering gdb radare2 strace ltrace checksec python3-ropgadget hexedit ghidra
  security_group auditing lynis clamav clamav-daemon rkhunter chkrootkit openscap-scanner auditd aide
  install_packages pipx flatpak
  if ensure_flathub; then install_flatpak org.zaproxy.ZAP; fi
  if ! command -v vol >/dev/null 2>&1; then install_pipx volatility3; fi
  manual 'Burp Suite Community: use the vendor installer at https://portswigger.net/burp/communitydownload (not auto-executed).'
  manual 'Wireshark non-root packet capture is NOT enabled. Opt in only if required: sudo usermod -aG wireshark "$(id -un)"; relogin.'
  manual 'No Kali rolling repositories were added; use a separate Kali VM for exact kali-linux-default.'
  mark_complete security
fi

if module development; then
  install_packages build-essential gcc g++ make cmake ninja-build git git-lfs gh \
    python3 python3-venv python3-dev python3-pip pipx python3-pip-whl \
    default-jdk golang-go rustc cargo ruby ruby-dev gdb shellcheck shfmt \
    pre-commit jq yq direnv fzf tmux ripgrep bat eza tree ncdu \
    openssh-client rsync pkg-config
  manual 'Python: prefer pipx for CLI apps and per-project virtualenvs; do not use global pip installs.'
  # Prefer the upstream-documented Flathub route, without silently adding a
  # separate third-party APT trust root.
  if command -v codium >/dev/null; then skip 'VSCodium already installed';
  elif ensure_flathub; then install_flatpak com.vscodium.codium
  else manual 'VSCodium: use official APT instructions at https://vscodium.com/install'; fi
  mark_complete development
fi

if module backups; then
  install_packages timeshift rsync
  manual "Configuration backups for this run: $BACKUP_DIR"
  mark_complete backups
fi

say '===== FINAL SUMMARY ====='
say "Successful package installs: $SUCCESS | failures: $FAILED | skipped: $SKIPPED"
if ((DRY_RUN)); then say 'Dry run complete: no changes made.'; exit 0; fi
say 'Manual actions and unavailable packages are recorded in the manifest.'
if [[ -s $MANIFEST ]]; then
  say 'Installation manifest summary:'
  awk -F '\t' '{count[$1]++} END {for (type in count) printf "  %-15s %d\n", type, count[type]}' "$MANIFEST" | sort
  say 'Selected follow-up items:'
  awk -F '\t' '$1=="MANUAL" || ($1=="SKIPPED" && $2 ~ /^Unavailable/) { print "  - " $2; if (++n==12) exit }' "$MANIFEST"
fi
say "Log: $LOG"
say "Manifest: $MANIFEST"
say "Backup: $BACKUP_DIR"
say "Restore: $0 --restore '$BACKUP_DIR'"
say "Verify: $0 --verify"
say 'Verify the XFCE appearance, login shell and power settings after logging back in.'
say 'No reboot, screen-lock removal (unless opted in), Kali repo mixing, or lid-close override performed.'
((FAILED == 0)) || exit 1
