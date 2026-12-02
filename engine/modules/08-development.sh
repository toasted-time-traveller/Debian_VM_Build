# sourced from workstation.sh
if module development; then
  install_development_catalogue
  manual 'Python: prefer pipx for CLI apps and per-project virtualenvs.'
  if command -v codium >/dev/null; then skip 'VSCodium already installed';
  elif ((ALLOW_EXTERNAL)); then
    if ((DRY_RUN)); then say 'Would configure VSCodium signed APT repository and install codium';
    else
      codium_key=$(mktemp)
      if curl -fsSL --max-time 60 https://gitlab.com/paulcarroty/vscodium-deb-rpm-repo/raw/master/pub.gpg -o "$codium_key" && gpg --batch --show-keys "$codium_key" >/dev/null; then
        if backup_root /usr/share/keyrings/workstation-vscodium.gpg && gpg --batch --yes --dearmor --output "$codium_key.gpg" "$codium_key" && sudo install -m 644 "$codium_key.gpg" /usr/share/keyrings/workstation-vscodium.gpg; then
          put_root /etc/apt/sources.list.d/workstation-vscodium.sources 644 <<'SOURCE'
Types: deb
URIs: https://download.vscodium.com/debs
Suites: vscodium
Components: main
Architectures: amd64 arm64
Signed-By: /usr/share/keyrings/workstation-vscodium.gpg
SOURCE
          if apt_update; then install_packages codium; else fail 'VSCodium repository refresh failed'; fi
          command -v codium >/dev/null || fail 'Native VSCodium not verified'
        else fail 'VSCodium key setup failed'; fi
      else fail 'VSCodium repository key download or parsing failed'; fi
      rm -f -- "$codium_key" "$codium_key.gpg"
    fi
  else manual 'VSCodium external repository disabled by selected policy'; fi
  mark_complete development
fi
