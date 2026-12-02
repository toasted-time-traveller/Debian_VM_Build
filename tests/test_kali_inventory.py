"""Read-only unit tests for installed-Kali metadata inventory rules."""
from __future__ import annotations

import importlib.util
import unittest
import tempfile
from pathlib import Path
from unittest.mock import patch


SOURCE = Path(__file__).resolve().parents[1] / 'engine/assets/kali-inventory.py'
spec = importlib.util.spec_from_file_location('kali_inventory', SOURCE)
assert spec and spec.loader
inventory = importlib.util.module_from_spec(spec)
spec.loader.exec_module(inventory)


class KaliInventoryTests(unittest.TestCase):
    def test_categories(self):
        self.assertEqual(inventory.category('nmap'), 'Reconnaissance')
        self.assertEqual(inventory.category('hashcat'), 'Passwords')
        self.assertEqual(inventory.category('autopsy'), 'Forensics')
        self.assertEqual(inventory.category('unknown-example'), 'Other')

    def test_package_dependency_closure(self):
        sample = '''kali-linux-default
          Depends: kali-tools-top10
          |Depends: nmap
          Depends: hashcat
          Recommends: aircrack-ng
          Suggests: unrelated
        '''
        with patch.object(inventory, 'capture', return_value=sample):
            self.assertEqual(inventory.package_closure(),
                             {'kali-linux-default', 'kali-tools-top10', 'nmap', 'hashcat', 'aircrack-ng'})

    def test_deduplication_and_terminal_metadata(self):
        with tempfile.TemporaryDirectory() as temp:
            base = Path(temp) / "kali-menu" / "applications"
            base.mkdir(parents=True)
            for name, title, terminal in (("a", "Sample App", "false"), ("b", "Sample App", "true"), ("c", "Terminal Example", "true")):
                (base / (name + ".desktop")).write_text(f"[Desktop Entry]\nName={title}\nExec=example %f\nTerminal={terminal}\n")
            with patch.object(inventory.shutil, "which", return_value="/usr/bin/example"):
                rows = inventory.desktop_entries([base])
            self.assertEqual([row[0] for row in rows], ["desktop", "desktop-terminal"])
            self.assertEqual(len(rows), 2)

    def test_safe_command_names(self):
        for value in ('nmap', 'john', 'msfconsole', 'gdb-multiarch'):
            self.assertTrue(inventory.valid_name(value))
        for value in ('bad tool', 'tool;echo', '../../oops', ''):
            self.assertFalse(inventory.valid_name(value))


if __name__ == '__main__':
    unittest.main()
