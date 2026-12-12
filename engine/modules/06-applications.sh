# sourced from workstation.sh; shares the engine's execution state.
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
  if [[ ,$SECURITY_CATEGORIES, != *",$category,"* ]]; then
    skip "Security category not selected: $category"
    return 0
  fi
  say "Security catalogue: $category (${#@} package candidates, Debian APT)"
  record CATALOGUE "$category" "${#@} Debian APT candidates"
  install_packages "$@"
}
