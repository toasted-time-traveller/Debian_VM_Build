# sourced from workstation.sh; shares the engine's execution state.
if module base; then
  if need_sudo && apt_update; then
    install_base_catalogue
  fi
  mark_complete base
fi
