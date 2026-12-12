# sourced from workstation.sh; shares the engine's execution state.
if module security; then
  # Deliberately install only individually available Debian packages; no Kali repositories.
  install_security_catalogue
  install_security_fallbacks
  if [[ ,$SECURITY_CATEGORIES, == *',web,'* ]]; then
    install_packages flatpak
    if ensure_flathub; then install_flatpak org.zaproxy.ZAP; fi
    manual 'Burp Suite Community: use the vendor installer at https://portswigger.net/burp/communitydownload (not auto-executed).'
  fi
  if [[ ,$SECURITY_CATEGORIES, == *',forensics,'* ]]; then
    install_packages pipx
    if ! command -v vol >/dev/null 2>&1 && ! command -v vol3 >/dev/null 2>&1; then install_pipx volatility3; fi
    ((DRY_RUN)) || command -v vol >/dev/null 2>&1 || [[ -x $HOME/.local/bin/vol ]] || manual 'Volatility 3: neither Debian nor pipx provided "vol"; ensure ~/.local/bin is on PATH after pipx install.'
  fi
  if [[ ,$SECURITY_CATEGORIES, == *',reconnaissance,'* ]]; then
    manual 'Wireshark non-root packet capture is NOT enabled. Opt in only if required: sudo usermod -aG wireshark "$(id -un)"; relogin.'
  fi
  manual 'No Kali rolling repositories were added; the Kali Default module uses a separate container.'
  mark_complete security
fi

