# The authentic default Kali toolset is installed in its own distrobox.
# Kali's rolling APT repositories are never added to the Debian host.
if module kali-default; then
  setup_kali_default
  mark_complete kali-default
fi
