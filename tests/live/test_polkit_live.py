"""LIVE integration: real polkitd + real pkexec + real PAM + the V8 pty driver.

Runs only as root with WSM_LIVE_TESTS=1 on a disposable machine (it creates a
temporary user and starts a system D-Bus and polkitd if none run).  It does
NOT test Kali, rootless Podman, systemd units or the graphical agent; those
need the VM test in docs/VM-TEST-PLAN.md.  Set WSM_POLKIT_PREFIX to test a
different polkit build (e.g. /opt/polkit128 built from the 128 tag).
"""
import os
import shutil
import subprocess
import sys
import time
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from v8support import ASSETS, load  # noqa: E402

PREFIX = os.environ.get('WSM_POLKIT_PREFIX', '')
PKEXEC = (f'{PREFIX}/bin/pkexec' if PREFIX else shutil.which('pkexec')) or ''
POLKITD = next((p for p in (f'{PREFIX}/lib/polkit-1/polkitd', '/usr/lib/polkit-1/polkitd', '/usr/libexec/polkitd') if PREFIX or 'opt' not in p and Path(p).exists()), '')
RUN = os.environ.get('WSM_LIVE_TESTS') == '1' and os.geteuid() == 0 and PKEXEC and POLKITD and shutil.which('setpriv') and shutil.which('dbus-daemon')


@unittest.skipUnless(RUN, 'live polkit tests need root, WSM_LIVE_TESTS=1, pkexec, polkitd, dbus-daemon, setpriv')
class LivePolkit(unittest.TestCase):
    USER, PASSWORD = 'wsmlive', 'Live-test-pass-7'

    @classmethod
    def setUpClass(cls):
        cls.rep = load('kali-auth-repair')
        subprocess.run(['useradd', '-M', '-s', '/usr/sbin/nologin', '-G', 'sudo', cls.USER], check=True)
        h = subprocess.run(['openssl', 'passwd', '-6', '-stdin'], input=cls.PASSWORD.encode() + b'\n', capture_output=True, check=True).stdout.decode().strip()
        subprocess.run(['chpasswd', '-e'], input=f'{cls.USER}:{h}\n'.encode(), check=True)
        os.chmod(PKEXEC, 0o4755)
        cls.started = []
        Path('/run/dbus').mkdir(exist_ok=True)
        if subprocess.run(['pgrep', '-x', 'dbus-daemon'], capture_output=True).returncode:
            Path('/run/dbus/pid').unlink(missing_ok=True)
            subprocess.run(['dbus-daemon', '--system', '--fork'], check=True)
        if subprocess.run(['pgrep', '-x', 'polkitd'], capture_output=True).returncode:
            cls.started.append(subprocess.Popen([POLKITD, '--no-debug'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
            time.sleep(2)

    @classmethod
    def tearDownClass(cls):
        for p in cls.started:
            p.terminate()
        subprocess.run(['userdel', cls.USER], check=False)

    def e2e(self, password, separate=False):
        inner = [PKEXEC, '/usr/bin/id', '-u']
        if separate:
            inner = ['sh', str(ASSETS / 'kali-ttyagent-run.sh'), *inner]
        return self.rep.pty_e2e(['setpriv', f'--reuid={self.USER}', f'--regid={self.USER}', '--init-groups', *inner], password, user=self.USER, prompt_timeout=30, total_timeout=60)

    def test_wrong_password_is_rejected_by_real_pam(self):
        r = self.e2e('definitely-wrong')
        self.assertFalse(r.ok)
        self.assertIn('pam-rejected', r.sig)

    def test_separate_unprivileged_agent_authenticates(self):
        r = self.e2e(self.PASSWORD, separate=True)
        self.assertTrue(r.ok, r.excerpt)
        self.assertEqual(r.exit_code, 0)

    def test_builtin_agent_result_is_classified(self):
        # Pass on fixed polkit; on polkit < 126 / socket-helper regressions the failure must be recognised, not hidden.
        r = self.e2e(self.PASSWORD)
        if not r.ok:
            self.assertIn('helper-session-mismatch', r.sig, r.excerpt)


if __name__ == '__main__':
    unittest.main()
