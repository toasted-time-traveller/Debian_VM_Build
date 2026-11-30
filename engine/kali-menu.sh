#!/usr/bin/env bash
# Export the installed Kali desktop applications into a dedicated XDG submenu.
# No fixed 10-15-program whitelist: discover desktop entries in the container.

install_kali_menu_from_container() {
  local entry slug display count=0
  if ((DRY_RUN)); then
    say 'Would discover all installed Kali .desktop applications and generate the Kali submenu.'
    return 0
  fi
  put "$HOME/.local/share/desktop-directories/debian-kali-tools.directory" 644 <<'DIRECTORY'
[Desktop Entry]
Type=Directory
Name=Kali
Comment=Installed Kali Linux default tools (Distrobox)
Icon=applications-science
DIRECTORY
  # Xfce normally merges xfce-applications-merged; generic menus merge
  # applications-merged. Each snippet is safe to include in either.
  for merge_dir in applications-merged xfce-applications-merged; do
    put "$HOME/.config/menus/$merge_dir/debian-kali-tools.menu" 644 <<'MENU'
<!DOCTYPE Menu PUBLIC "-//freedesktop//DTD Menu 1.0//EN"
 "http://www.freedesktop.org/standards/menu-spec/menu-1.0.dtd">
<Menu>
 <Name>Applications</Name>
 <Menu>
  <Name>Kali</Name>
  <Directory>debian-kali-tools.directory</Directory>
  <Include><Category>X-Kali-Tools</Category></Include>
 </Menu>
</Menu>
MENU
  done
  put "$HOME/.local/share/applications/debian-kali-terminal.desktop" 644 <<'TERMINAL'
[Desktop Entry]
Type=Application
Name=Kali Linux Terminal (All Tools)
Comment=Open the Kali container; all kali-linux-default commands are available here
Exec=distrobox enter --name workstation-kali
TryExec=distrobox
Icon=utilities-terminal
Terminal=true
Categories=X-Kali-Tools;
TERMINAL

  # Discover every desktop launcher the *installed* Kali tools provide.
  # Never trust unvalidated path strings from a container when constructing
  # host entries, even with an official image.
  if ! in_kali sh -lc 'for f in /usr/share/applications/*.desktop /usr/share/kali-menu/applications/*.desktop; do [ -f "$f" ] && printf "%s\n" "$f"; done' > "$RUN_DIR/kali-desktop-list.txt"; then
    fail 'Kali desktop application enumeration failed.'
    return 0
  fi
  while IFS= read -r entry; do
    [[ $entry =~ ^/usr/share/(applications|kali-menu/applications)/[a-zA-Z0-9_.+-]+\.desktop$ ]] || continue
    slug="$(basename "$entry" .desktop)"
    # A unique launcher for each entry; desktop file path contains no spaces.
    display="${slug//-/ }"
    put "$HOME/.local/share/applications/debian-kali-$slug.desktop" 644 <<ENTRY
[Desktop Entry]
Type=Application
Name=Kali: $display
Comment=Run installed Kali application in the workstation-kali container
Exec=distrobox enter --name workstation-kali -- gio launch $entry
TryExec=distrobox
Icon=applications-science
Terminal=false
Categories=X-Kali-Tools;
ENTRY
    count=$((count+1))
  done < "$RUN_DIR/kali-desktop-list.txt"
  record MENU kali "$count detected desktop app launchers plus Kali Terminal"
  say "Kali submenu prepared: $count detected desktop launchers + a Kali Terminal with the entire default toolset."
  manual 'Some Kali CLI utilities have no graphical .desktop launcher; open Kali Terminal for those commands. Log out/in to refresh the XFCE menu.'
}
