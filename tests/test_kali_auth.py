import importlib.util
from pathlib import Path
import unittest
from unittest.mock import patch
p=Path(__file__).resolve().parents[1]/'engine/assets/kali-desktop-launch.py'
s=importlib.util.spec_from_file_location('authlaunch',p); m=importlib.util.module_from_spec(s); s.loader.exec_module(m)
class AuthTests(unittest.TestCase):
    def test_exact_error(self):
        self.assertTrue(m.needs_authentication_retry('Error executing command as another user: No authentication agent found.'))
        self.assertFalse(m.needs_authentication_retry('Authentication failed'))
        self.assertFalse(m.needs_authentication_retry('Permission denied'))
    def test_terminal_retry(self):
        with patch.object(m.shutil,'which',return_value='/usr/bin/x-terminal-emulator'), patch.object(m.subprocess,'Popen') as pop:
            self.assertTrue(m.terminal_retry('/usr/share/kali-menu/applications/example.desktop'))
            self.assertEqual(pop.call_args.args[0][-2:],['auth-terminal','/usr/share/kali-menu/applications/example.desktop'])
    def test_no_terminal(self):
        with patch.object(m.shutil,'which',return_value=None): self.assertFalse(m.terminal_retry('example'))
    def test_no_tty_rejected(self):
        with patch.object(m.sys.stdin,'isatty',return_value=False): self.assertEqual(m.main('auth-terminal','/usr/share/kali-menu/applications/example.desktop'),2)
