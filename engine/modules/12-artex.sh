# shellcheck shell=bash
# sourced from workstation.sh; shares the engine's execution state.
# Last on purpose: the longest module, and everything else is already usable if it fails.
if module artex; then
  artex_module
  mark_complete artex
fi
