import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

root = Path(__file__).resolve().parents[1] / 'engine/assets'
def load(name):
    spec = importlib.util.spec_from_file_location(name, root / (name + '.py'))
    mod = importlib.util.module_from_spec(spec); spec.loader.exec_module(mod); return mod
launch = load('kali-desktop-launch')
audit = load('kali-audit')
TARGET = '/usr/share/kali-menu/applications/example.desktop'

class V6Tests(unittest.TestCase):
    def test_public_website(self):
        self.assertEqual(launch.launch_plan(TARGET, ['firefox-esr', 'https://www.example.org/'], False)[0], ['xdg-open', 'https://www.example.org/'])
    def test_local_browser(self):
        for url in ['http://localhost:8000', 'http://127.0.0.1:8000', 'http://example.local']:
            args, note = launch.launch_plan(TARGET, ['firefox-esr', url], False)
            self.assertIn('distrobox', args); self.assertIn('profile', note); self.assertEqual(args[-1], url)
    def test_explicit_profile_preserved(self):
        argv = ['firefox', '--profile', '/tmp/example']
        self.assertEqual(launch.launch_plan(TARGET, argv, False)[0], launch.container_application(False, *argv))
    def test_active_selection(self):
        with tempfile.TemporaryDirectory() as d, patch.object(launch.Path, 'home', return_value=Path(d)):
            self.assertEqual(launch.active_box(), 'workstation-kali')
            p = Path(d)/'.local/share/debian-workstation/active-kali-box'; p.parent.mkdir(parents=True)
            p.write_text('workstation-kali-v6\n'); self.assertIn('workstation-kali-v6', launch.command(False, 'true'))
            p.write_text('other\n'); self.assertRaises(ValueError, launch.active_box)
    def test_static_audit(self):
        ctx = {'conf': {}, 'caps': set(), 'polkitd': 'inactive', 'service': lambda unit: 'inactive'}
        with tempfile.TemporaryDirectory() as d:
            p = Path(d)/'sample.desktop'; p.write_text('[Desktop Entry]\nName=Sample\nExec=pkexec example\nTerminal=false\n')
            row = audit.audit(p, ctx)
            self.assertIn('polkit-direct', row[4]); self.assertEqual(row[3], 'missing-dependencies')
            p.write_text('[Desktop Entry]\nName=Sample\nExec=firefox https://example.org\nTerminal=false\n')
            self.assertIn('browser:', audit.audit(p, ctx)[4])
