# shellcheck shell=bash
# sourced from workstation.sh; shares the engine's execution state.
if module vm-integration; then
  vm_module
  mark_complete vm-integration
fi
