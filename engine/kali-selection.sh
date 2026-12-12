# Only the two installer-managed names are accepted. No environment override.
kali_active_box() {
  local f="$HOME/.local/share/debian-workstation/active-kali-box" name=workstation-kali
  if [[ -f $f ]]; then IFS= read -r name < "$f" || :; fi
  case "$name" in workstation-kali|workstation-kali-v6) printf '%s\n' "$name";; *) echo 'Invalid active Kali selection' >&2; return 1;; esac
}
