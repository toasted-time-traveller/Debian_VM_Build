#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"

for script in "$ROOT/setup.sh" "$ROOT/engine/refresh-kali-menu.sh" "$ROOT/engine/workstation.sh" "$ROOT/engine/catalogue.sh" "$ROOT/engine/kali-menu.sh" "$ROOT/engine/kali-container.sh" "$ROOT"/engine/modules/*.sh "$ROOT"/tests/*.sh; do bash -n "$script"; done
bash -n "$ROOT/setup.sh" "$ROOT/engine/workstation.sh" "$ROOT/engine/catalogue.sh" "$ROOT/engine/kali-menu.sh" "$ROOT/engine/kali-container.sh" "$ROOT"/engine/modules/*.sh "$ROOT/tests/test_desktop_integration.sh" "$ROOT/tests/test_kali_container.sh"
/usr/bin/python3 -m py_compile "$ROOT/app/gui.py" "$ROOT/app/assessment.py" "$ROOT/app/workstation_profile.py" "$ROOT/tests/test_profiles.py" "$ROOT/tests/test_assessment.py"
/usr/bin/python3 -m unittest discover -s "$ROOT/tests" -v
bash "$ROOT/engine/workstation.sh" --self-test
bash "$ROOT/setup.sh" --plan --only power,zsh >/dev/null
if bash "$ROOT/setup.sh" --plan --only appearance >/dev/null 2>&1; then
  echo '[FAIL] removed appearance module was accepted'; exit 1
fi
bash "$ROOT/setup.sh" --plan --only security --security-categories web >/dev/null
bash "$ROOT/setup.sh" --plan --only kali-default >/dev/null
bash "$ROOT/tests/test_desktop_integration.sh"
bash "$ROOT/tests/test_gnome_compat.sh"
bash "$ROOT/tests/test_kali_container.sh"
bash "$ROOT/tests/test_kali_menu_refresh.sh"
bash "$ROOT/tests/test_kali_v6.sh"
if bash "$ROOT/setup.sh" --plan --security-categories definitely-unknown >/dev/null 2>&1; then
  echo '[FAIL] invalid security catalogue was accepted'; exit 1
fi

if command -v shellcheck >/dev/null; then
  shellcheck "$ROOT/setup.sh" "$ROOT/engine/workstation.sh" "$ROOT/engine/catalogue.sh" "$ROOT/engine/kali-menu.sh" "$ROOT"/engine/modules/*.sh
else
  echo '[SKIP] ShellCheck is not installed in this environment.'
fi
echo 'Static, unit, and non-destructive smoke tests completed.'
echo 'A fresh Debian 13 XFCE VM test remains necessary before production use.'
