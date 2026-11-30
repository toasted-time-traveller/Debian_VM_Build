# sourced from workstation.sh; shares the engine's execution state.
if module backups; then
  install_packages timeshift rsync
  manual "Configuration backups for this run: $BACKUP_DIR"
  mark_complete backups
fi

