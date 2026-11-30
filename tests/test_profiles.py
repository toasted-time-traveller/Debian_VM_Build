#!/usr/bin/env python3
"""Tests for UI-independent profile handling, safe on any machine."""
import tempfile
import unittest
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "app"))
from workstation_profile import MODULES, PRESETS, engine_arguments, normalise, read_profile, save_profile


class ProfileTests(unittest.TestCase):
    def test_all_presets_only_contain_supported_modules(self):
        for name, modules in PRESETS.items():
            with self.subTest(name=name):
                self.assertTrue(modules)
                self.assertTrue(set(modules).issubset(MODULES))

    def test_profiles_have_meaningfully_distinct_plans(self):
        self.assertEqual(len({tuple(modules) for modules in PRESETS.values()}), len(PRESETS))
        self.assertIn('kali-default', PRESETS['Complete'])
        self.assertIn('kali-default', PRESETS['Security'])
        self.assertNotIn('kali-default', PRESETS['Essential'])
        self.assertIn('development', PRESETS['Developer'])
        self.assertNotIn('security', PRESETS['Developer'])

    def test_kali_requires_external_image_sources(self):
        with self.assertRaises(ValueError):
            normalise(['kali-default'], False, False)

    def test_round_trip(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "profile.ini"
            expected = normalise(["base", "zsh", "development"], False, False)
            save_profile(path, expected)
            self.assertEqual(read_profile(path), expected)
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)

    def test_invalid_input(self):
        with self.assertRaises(ValueError):
            normalise(["not-a-module"], True, False)
        with self.assertRaises(ValueError):
            normalise([], True, False)

    def test_engine_arguments(self):
        args = engine_arguments(normalise(["base", "zsh"], False, True))
        self.assertEqual(args[:2], ["--only", "base,zsh"])
        self.assertNotIn('--theme', args)
        self.assertIn('--no-external', args)
        self.assertIn('--disable-idle-lock', args)

    def test_legacy_profile_ignores_old_appearance(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'old.ini'
            path.write_text('[workstation]\nmodules = base,appearance,zsh\ntheme = cinematic\n')
            profile = read_profile(path)
            self.assertEqual(profile['modules'], ('base', 'zsh'))


if __name__ == "__main__":
    unittest.main()
