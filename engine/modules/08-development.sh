# sourced from workstation.sh; shares the engine's execution state.
if module development; then
  install_development_catalogue
  manual 'Python: prefer pipx for CLI apps and per-project virtualenvs; do not use global pip installs.'
  # Prefer the upstream-documented Flathub route, without silently adding a
  # separate third-party APT trust root.
  if command -v codium >/dev/null; then skip 'VSCodium already installed';
  elif ensure_flathub; then install_flatpak com.vscodium.codium
  else manual 'VSCodium: use official APT instructions at https://vscodium.com/install'; fi
  mark_complete development
fi

