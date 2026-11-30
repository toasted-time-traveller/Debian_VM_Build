#!/usr/bin/env bash
# Inventory-driven Kali Default launcher generation. This file is sourced.

readonly KALI_GROUPS=(General Reconnaissance Vulnerability Web Passwords Wireless Exploitation Sniffing Forensics Reverse Reporting Other)

install_kali_launcher_wrapper() {
  put "$HOME/.local/bin/debian-kali-launch" 755 <<'LAUNCH'
#!/usr/bin/env bash
set -Eeuo pipefail
kind="${1:-}"; target="${2:-}"
[[ $kind == desktop || $kind == cli ]] || { echo 'Invalid Kali launcher type' >&2; exit 2; }
command -v distrobox >/dev/null || { echo 'Distrobox is not installed' >&2; exit 1; }
if [[ $kind == desktop ]]; then
  [[ $target =~ ^/usr/share/(applications|kali-menu/applications)/[a-zA-Z0-9_.+-]+\.desktop$ ]] || exit 2
  exec distrobox enter --name workstation-kali -- gio launch "$target"
fi
[[ $target =~ ^[a-zA-Z0-9][a-zA-Z0-9_.+@-]*$ || $target =~ ^/opt/[a-zA-Z0-9_./+@-]+$ ]] || exit 2
# Terminal=true on the host desktop entry opens a terminal. Display help if
# supported, then leave an interactive shell ready for the user's arguments.
exec distrobox enter --name workstation-kali -- bash -ic '
  tool="$1"
  printf "Kali command: %s\n" "$tool"
  if ! command -v "$tool" >/dev/null 2>&1; then
    printf "This command is no longer installed. Rerun the Kali menu generator.\n"
  else
    printf "Usage preview (up to 4 seconds):\n"
    if command -v timeout >/dev/null 2>&1; then
      timeout 4 "$tool" --help 2>&1 | head -45 || true
    fi
  fi
  printf "\nEnter %s and any required arguments at the prompt below.\n" "$tool"
  exec bash -i
' bash "$target"
LAUNCH
}

install_kali_menu_from_container() {
  local inventory="$RUN_DIR/kali-inventory.tsv" kind target group name package category_id file_id
  local count=0 cli_count=0 desktop_count=0 ignored=0
  local generated="$RUN_DIR/kali-launchers-created.txt"
  if ((DRY_RUN)); then
    say 'Would inventory installed Kali Default dependency commands and desktop entries, generate a launcher for each and create category submenus.'
    return 0
  fi
  if ! in_kali python3 - < "$ENGINE_DIR/assets/kali-inventory.py" > "$inventory"; then
    fail 'Could not inventory Kali Default. No menu changes were made.'
    return 0
  fi
  [[ -s $inventory ]] || { fail 'Kali inventory was empty; no menu entries generated.'; return 0; }
  : > "$generated"

  install_kali_launcher_wrapper
  put "$HOME/.local/share/desktop-directories/debian-kali-tools.directory" 644 <<'DIRECTORY'
[Desktop Entry]
Type=Directory
Name=Kali Tools
Icon=applications-science
DIRECTORY

  for group in "${KALI_GROUPS[@]}"; do
    put "$HOME/.local/share/desktop-directories/debian-kali-$group.directory" 644 <<DIRECTORY
[Desktop Entry]
Type=Directory
Name=$group
Icon=applications-science
DIRECTORY
  done

  for merge_dir in applications-merged xfce-applications-merged; do
    {
      printf '%s\n' '<!DOCTYPE Menu PUBLIC "-//freedesktop//DTD Menu 1.0//EN" "http://www.freedesktop.org/standards/menu-spec/menu-1.0.dtd">'
      printf '%s\n' '<Menu><Name>Applications</Name><Menu><Name>Kali</Name><Directory>debian-kali-tools.directory</Directory>'
      for group in "${KALI_GROUPS[@]}"; do
        printf '<Menu><Name>%s</Name><Directory>debian-kali-%s.directory</Directory><Include><Category>X-Kali-%s</Category></Include></Menu>\n' "$group" "$group" "$group"
      done
      printf '%s\n' '</Menu></Menu>'
    } | put "$HOME/.config/menus/$merge_dir/debian-kali-tools.menu" 644
  done

  put "$HOME/.local/share/applications/debian-kali-terminal.desktop" 644 <<'TERMINAL'
[Desktop Entry]
Type=Application
Name=Kali Terminal
Comment=Open the Kali Default container terminal
Exec=distrobox enter --name workstation-kali
TryExec=distrobox
Icon=utilities-terminal
Terminal=true
Categories=X-Kali-Tools;X-Kali-General;
TERMINAL

  while IFS=$'\t' read -r kind target group name package; do
    [[ $kind == desktop || $kind == cli ]] || { ignored=$((ignored+1)); continue; }
    case " ${KALI_GROUPS[*]} " in *" $group "*) ;; *) group=Other;; esac
    if [[ $kind == desktop ]]; then
      [[ $target =~ ^/usr/share/(applications|kali-menu/applications)/[a-zA-Z0-9_.+-]+\.desktop$ ]] || { ignored=$((ignored+1)); continue; }
      if [[ $target == /usr/share/kali-menu/applications/* ]]; then
        file_id="desktop-kali-$(basename "$target" .desktop)"
      else
        file_id="desktop-$(basename "$target" .desktop)"
      fi
      desktop_count=$((desktop_count+1))
    else
      [[ $target =~ ^[a-zA-Z0-9][a-zA-Z0-9_.+@-]*$ || $target =~ ^/opt/[a-zA-Z0-9_./+@-]+$ ]] || { ignored=$((ignored+1)); continue; }
      file_id="cli-${target//\//_}"
      cli_count=$((cli_count+1))
    fi
    # Contain category labels and names to values safe for .desktop key files.
    name="${name//$'\r'/ }"; name="${name//$'\n'/ }"; name="${name//$'\t'/ }"
    printf '%s\n' "debian-kali-$file_id.desktop" >> "$generated"
    put "$HOME/.local/share/applications/debian-kali-$file_id.desktop" 644 <<ENTRY
[Desktop Entry]
Type=Application
Name=Kali: $name
Comment=Installed by $package in the Kali Default container
Exec=$HOME/.local/bin/debian-kali-launch $kind $target
TryExec=distrobox
Icon=$(if [[ $kind == cli ]]; then printf utilities-terminal; else printf applications-science; fi)
Terminal=$(if [[ $kind == cli ]]; then printf true; else printf false; fi)
Categories=X-Kali-Tools;X-Kali-$group;
ENTRY
    count=$((count+1))
  done < "$inventory"

  # Prune only obsolete tool launchers belonging to this installer. Preserve
  # terminal/browser entries, and back up each removed file for restoration.
  local old_launcher
  for old_launcher in "$HOME"/.local/share/applications/debian-kali-{desktop,cli}-*.desktop; do
    [[ -f $old_launcher ]] || continue
    if ! grep -Fxq -- "$(basename "$old_launcher")" "$generated"; then
      backup "$old_launcher" || { fail "Could not back up stale launcher: $old_launcher"; continue; }
      rm -f -- "$old_launcher" || fail "Could not remove stale launcher: $old_launcher"
    fi
  done

  record MENU kali "desktop=$desktop_count cli=$cli_count ignored=$ignored"
  say "Kali inventory menu: $desktop_count desktop entries, $cli_count CLI commands, $ignored rejected entries."
  if ((ignored)); then fail "$ignored Kali inventory entries could not be exported"; fi
  if ((count == 0)); then fail 'No Kali menu launchers were exported.'; fi
  manual "Kali inventory: $inventory. Tool argument requirements vary; terminal launchers provide a usage preview and interactive prompt."

  if [[ ${TARGET_DESKTOP:-} == gnome ]]; then
    configure_gnome_kali_folders
  fi
}

configure_gnome_kali_folders() {
  if [[ -z ${DBUS_SESSION_BUS_ADDRESS:-} ]] || ! command -v gsettings >/dev/null; then
    manual 'GNOME app folders must be configured while logged into GNOME; launchers are still searchable in the app grid.'
    return 0
  fi
  # GNOME Shell offers flat app folders, not XFCE-style nested menu hierarchy.
  # Create category-labelled folders while retaining existing app folders.
  local group folder_id schema current updated
  current="$(gsettings get org.gnome.desktop.app-folders folder-children)" || { fail 'GNOME app folders unavailable'; return 0; }
  for group in "${KALI_GROUPS[@]}"; do
    folder_id="Kali-$group"
    schema="org.gnome.desktop.app-folders.folder:/org/gnome/desktop/app-folders/folders/$folder_id/"
    if ! gsettings set "$schema" name "'Kali - $group'" ||
       ! gsettings set "$schema" categories "['X-Kali-$group']"; then
      fail "GNOME Kali $group folder could not be configured"
      continue
    fi
  done
  updated="$(python3 - "$current" "${KALI_GROUPS[@]}" <<'PY'
import ast, sys
try:
    folders = ast.literal_eval(sys.argv[1].removeprefix('@as '))
    assert isinstance(folders, list) and all(isinstance(x, str) for x in folders)
    for group in sys.argv[2:]:
        name = 'Kali-' + group
        if name not in folders:
            folders.append(name)
    print(repr(folders))
except (SyntaxError, ValueError, AssertionError):
    raise SystemExit(1)
PY
)" || { fail 'Could not parse GNOME existing app folders'; return 0; }
  gsettings set org.gnome.desktop.app-folders folder-children "$updated" || fail 'GNOME folder list could not be updated'
}
