"""kali-app-diag.py: verdict logic on fixture launcher logs (REAL parsing) with a fake podman/distrobox (SIMULATED)."""
import contextlib
import io
import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from v8support import load

diag = load('kali-app-diag')


class AppDiag(unittest.TestCase):
    def setUp(self):
        self.d = Path(tempfile.mkdtemp())
        b = self.d / 'bin'; b.mkdir()
        for n in ('podman', 'distrobox'):
            (b / n).write_text('#!/bin/sh\necho "fake $0 $*" | head -c 80; echo\nexit 0\n'); (b / n).chmod(0o755)
        logs = self.d / '.local/state/debian-workstation/launcher-logs'; logs.mkdir(parents=True)
        (logs / 'a.log').write_text('Target: /usr/share/kali-menu/applications/armitage.desktop\nSHELL=/bin/bash\nCould not connect to server: Connection refused (PG::ConnectionBad)\nExit code: 1\n')
        (logs / 'b.log').write_text('Target: /usr/share/applications/ettercap.desktop\nError executing command as another user: No authentication agent found.\npassword=hunter2 hash $6$abc$defghij\nExit code: 1\n')
        (logs / 'c.log').write_text('Target: /usr/share/applications/burpsuite.desktop\nExit code: 0\n')
        env = {'PATH': f'{b}:/usr/bin:/bin', 'HOME': str(self.d), 'XDG_STATE_HOME': str(self.d / '.local/state')}
        p = mock.patch.dict(os.environ, env, clear=True); p.start(); self.addCleanup(p.stop)
        mock.patch.object(diag.Path, 'home', return_value=self.d).start(); self.addCleanup(mock.patch.stopall)

    def run_diag(self, *args):
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf), mock.patch.object(diag.sys, 'argv', ['x', *args]):
            self.assertEqual(diag.main(), 0)
        return buf.getvalue()

    def test_verdicts_and_secret_filtering(self):
        out = self.run_diag()
        self.assertIn('VERDICT [database-service]', out)     # armitage: PostgreSQL, not Polkit
        self.assertIn('VERDICT [no-agent]', out)             # ettercap
        self.assertNotIn('burpsuite.desktop', out)           # healthy app not listed unless requested
        self.assertNotIn('hunter2', out); self.assertNotIn('$6$abc', out)
        self.assertIn('V8 session-launcher support in installed launcher: False', out)

    def test_report_saved_mode_600(self):
        self.run_diag()
        files = list((self.d / '.local/state/debian-workstation/kali-auth').glob('apps-diag-*.txt'))
        self.assertEqual(len(files), 1)
        self.assertEqual(oct(files[0].stat().st_mode & 0o777), '0o600')

    def test_named_healthy_app_reports_ok(self):
        self.assertIn('VERDICT [ok]', self.run_diag('burpsuite'))

    def test_signature_table(self):
        self.assertEqual(diag.verdicts('Cannot open display :0')[0][0], 'display')
        self.assertEqual(diag.verdicts('all fine'), [])


if __name__ == '__main__':
    unittest.main()
