#!/usr/bin/env python3
"""V9 tests: profile/engine module sync, dark-mode plumbing and the Dolphin Places helper.

Fixture-based: no Dolphin, no desktop session, no package installs.
"""
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "app"))
from workstation_profile import (MODULES, PRESETS, engine_arguments, normalise,  # noqa: E402
                                 read_profile, save_profile)

HELPER = ROOT / "engine" / "assets" / "dolphin-places.py"
XBEL = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE xbel>
<xbel xmlns:bookmark="http://www.freedesktop.org/standards/desktop-bookmarks" xmlns:kdepriv="http://www.kde.org/kdepriv" xmlns:mime="http://www.freedesktop.org/standards/shared-mime-info">
 <bookmark href="file://{home}">
  <title>Home</title>
  <info>
   <metadata owner="http://freedesktop.org">
    <bookmark:icon name="user-home"/>
   </metadata>
   <metadata owner="http://www.kde.org">
    <ID>1700000000/0</ID>
    <isSystemItem>true</isSystemItem>
   </metadata>
  </info>
 </bookmark>
 <bookmark href="trash:/">
  <title>Trash</title>
  <info>
   <metadata owner="http://freedesktop.org">
    <bookmark:icon name="user-trash"/>
   </metadata>
   <metadata owner="http://www.kde.org">
    <ID>1700000000/1</ID>
    <isSystemItem>true</isSystemItem>
    <IsHidden>true</IsHidden>
   </metadata>
  </info>
 </bookmark>
</xbel>
"""


def run_helper(home: Path, places: Path, *extra: str) -> subprocess.CompletedProcess:
    return subprocess.run([sys.executable, "-I", str(HELPER), "--file", str(places), "--home", str(home), *extra],
                          capture_output=True, text=True, env={"PATH": "/usr/bin:/bin"})


class ModuleSync(unittest.TestCase):
    def test_python_and_bash_module_lists_match(self):
        text = (ROOT / "engine" / "workstation.sh").read_text()
        bash = re.search(r"readonly MODULES=\(([^)]*)\)", text).group(1).split()
        self.assertEqual(tuple(bash), MODULES)

    def test_every_module_has_an_engine_script_and_nothing_extra(self):
        scripts = "".join(p.read_text() for p in sorted((ROOT / "engine" / "modules").glob("*.sh")))
        declared = set(re.findall(r"^if module ([a-z-]+); then", scripts, re.M))
        self.assertEqual(declared, set(MODULES))

    def test_presets_are_valid_and_artex_has_external(self):
        for name, modules in PRESETS.items():
            self.assertTrue(set(modules) <= set(MODULES), name)
        for name in ("Complete", "Security"):
            self.assertIn("artex", PRESETS[name])
        self.assertNotIn("artex", PRESETS["Essential"])
        self.assertEqual(len({tuple(m) for m in PRESETS.values()}), len(PRESETS))


class ProfileV9(unittest.TestCase):
    def test_dark_mode_defaults_off_and_has_no_flag(self):
        config = normalise(["base", "desktop-prefs"], True, False)
        self.assertFalse(config["dark_mode"])
        self.assertNotIn("--dark-mode", engine_arguments(config))

    def test_dark_mode_round_trip_and_flag(self):
        config = normalise(["base", "desktop-prefs"], True, False, dark_mode=True)
        self.assertIn("--dark-mode", engine_arguments(config))
        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / "p.ini"
            save_profile(path, config)
            self.assertEqual(read_profile(path), config)

    def test_dark_mode_requires_its_module(self):
        with self.assertRaises(ValueError):
            normalise(["base"], True, False, dark_mode=True)

    def test_artex_requires_external_sources(self):
        with self.assertRaises(ValueError):
            normalise(["artex"], False, False)
        self.assertIn("artex", normalise(["artex"], True, False)["modules"])

    def test_v8_profiles_still_load(self):
        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / "old.ini"
            path.write_text("[workstation]\nmodules = base,zsh\nexternal = true\ndisable_idle_lock = false\n")
            config = read_profile(path)
            self.assertEqual(config["modules"], ("base", "zsh"))
            self.assertFalse(config["dark_mode"])


class DolphinPlaces(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.home = Path(self.tmp.name) / "home"
        for name in ("Documents", "Downloads", "Music", "Pictures", "Videos", "Desktop"):
            (self.home / name).mkdir(parents=True)
        self.places = self.home / ".local/share/user-places.xbel"
        self.places.parent.mkdir(parents=True)

    def tearDown(self):
        self.tmp.cleanup()

    def test_absent_file_is_not_created(self):
        result = run_helper(self.home, self.places)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(self.places.exists())

    def test_adds_missing_keeps_existing_bytes_and_hidden_flags(self):
        original = XBEL.format(home=self.home)
        self.places.write_text(original)
        result = run_helper(self.home, self.places)
        self.assertEqual(result.returncode, 0, result.stderr)
        updated = self.places.read_text()
        self.assertTrue(updated.startswith(original[:original.rindex("</xbel>")]))  # nothing before the insertion changed
        for name in ("Documents", "Downloads", "Music", "Pictures", "Videos", "Desktop"):
            self.assertIn(f'href="file://{self.home}/{name}"', updated)
        self.assertEqual(updated.count('href="file://' + str(self.home) + '"'), 1)  # Home not duplicated
        self.assertIn("<IsHidden>true</IsHidden>", updated)  # user's hidden Trash stays hidden
        import xml.etree.ElementTree as ET
        ET.fromstring(updated)

    def test_idempotent(self):
        self.places.write_text(XBEL.format(home=self.home))
        run_helper(self.home, self.places)
        first = self.places.read_text()
        again = run_helper(self.home, self.places)
        self.assertEqual(again.returncode, 0)
        self.assertEqual(self.places.read_text(), first)
        self.assertIn("to add: 0", again.stdout)

    def test_respects_user_dirs_and_skips_missing_dirs(self):
        (self.home / "Dokumente").mkdir()
        (self.home / ".config").mkdir()
        (self.home / ".config/user-dirs.dirs").write_text('XDG_DOCUMENTS_DIR="$HOME/Dokumente"\n')
        (self.home / "Videos").rmdir()
        self.places.write_text(XBEL.format(home=self.home))
        env_run = subprocess.run([sys.executable, "-I", str(HELPER), "--file", str(self.places), "--home", str(self.home)],
                                 capture_output=True, text=True, env={"PATH": "/usr/bin:/bin", "XDG_CONFIG_HOME": str(self.home / ".config")})
        self.assertEqual(env_run.returncode, 0, env_run.stderr)
        text = self.places.read_text()
        self.assertIn("/Dokumente", text)
        self.assertNotIn("/Videos", text)

    def test_dry_run_changes_nothing_and_malformed_is_refused(self):
        self.places.write_text(XBEL.format(home=self.home))
        before = self.places.read_text()
        result = run_helper(self.home, self.places, "--dry-run")
        self.assertEqual(result.returncode, 0)
        self.assertIn("add: Documents", result.stdout)
        self.assertEqual(self.places.read_text(), before)
        self.places.write_text("<xbel><bookmark")
        bad = run_helper(self.home, self.places)
        self.assertEqual(bad.returncode, 3)
        self.assertEqual(self.places.read_text(), "<xbel><bookmark")

    def test_extra_entry_for_host_share(self):
        share = self.home / "HostShare"
        share.mkdir()
        self.places.write_text(XBEL.format(home=self.home))
        run_helper(self.home, self.places, f"--extra={share}|Host share|folder-remote")
        text = self.places.read_text()
        self.assertIn("Host share", text)
        self.assertIn('bookmark:icon name="folder-remote"', text)


if __name__ == "__main__":
    unittest.main()
