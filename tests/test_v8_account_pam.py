"""Account repair and PAM checks.

REAL: scratch passwd/shadow files, the real `pwconv` utility, and (when run as
root with WSM_LIVE_TESTS=1) real libpam against real /etc/shadow.
"""
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

from v8support import ASSETS, load

acct = load('kali-account-state')
HASH = '$6$salt$' + 'A' * 86


def scratch(passwd_field, shadow_field):
    d = Path(tempfile.mkdtemp())
    (d / 'etc').mkdir()
    (d / 'etc/passwd').write_text(f'root:x:0:0:root:/root:/bin/bash\nanon:{passwd_field}:1000:1000::/home/anon:/bin/bash\n')
    (d / 'etc/shadow').write_text(f'root:*:1::::::\nanon:{shadow_field}:1::::::\n')
    (d / 'etc/shadow').chmod(0o640)
    return d


class AccountState(unittest.TestCase):
    def test_classification_never_exposes_hash(self):
        d = scratch('*', HASH)
        res = acct.inspect(d, 'anon')
        self.assertEqual(res['passwd_field'], 'star')
        self.assertEqual(res['shadow_field'], 'hash:sha512')
        self.assertNotIn('AAAA', str(res))
        self.assertFalse(res['consistent'])
        self.assertEqual(res['effective'], 'passwd-field-star')  # pam_unix would treat this account as locked

    def test_normalise_preserves_existing_hash(self):
        for field in ('*', ''):
            d = scratch(field, HASH)
            res = acct.normalise(d, 'anon')
            self.assertTrue(res['changed'])
            self.assertTrue(res['after']['usable_credential'])
            self.assertIn(HASH, (d / 'etc/shadow').read_text())
            self.assertIn('anon:x:1000', (d / 'etc/passwd').read_text())

    def test_normalise_is_noop_when_consistent(self):
        d = scratch('x', HASH)
        before = (d / 'etc/shadow').read_text()
        self.assertFalse(acct.normalise(d, 'anon')['changed'])
        self.assertEqual(before, (d / 'etc/shadow').read_text())

    def test_missing_shadow_entry_created_locked_not_blank(self):
        d = scratch('*', HASH)
        (d / 'etc/shadow').write_text('root:*:1::::::\n')
        acct.normalise(d, 'anon')
        entry = [l for l in (d / 'etc/shadow').read_text().splitlines() if l.startswith('anon:')][0]
        self.assertTrue(entry.split(':')[1].startswith('!'))

    @unittest.skipUnless(shutil.which('pwconv') and os.geteuid() == 0, 'pwconv -R needs root (it is run against a scratch directory only)')
    def test_documents_why_blind_pwconv_is_unsafe(self):
        """Experiment behind the V8 design: pwconv overwrites a good shadow hash."""
        for field, expected in (('*', '*'), ('', '')):
            d = scratch(field, HASH)
            subprocess.run(['pwconv', '-R', str(d)], check=True, stderr=subprocess.DEVNULL)
            got = [l for l in (d / 'etc/shadow').read_text().splitlines() if l.startswith('anon:')][0].split(':')[1]
            self.assertEqual(got, expected, 'pwconv no longer clobbers the hash; revisit kali-account-state.py rationale')

    def test_refuses_system_accounts_and_bad_names(self):
        d = scratch('*', HASH)
        with self.assertRaises(SystemExit):
            acct.normalise(d, 'root')
        with self.assertRaises(SystemExit):
            acct.need_user(d, 'a;b')

    def test_inplace_write_keeps_inode_for_bind_mounts(self):
        d = scratch('*', HASH)
        ino = os.stat(d / 'etc/passwd').st_ino
        acct.normalise(d, 'anon')
        self.assertEqual(ino, os.stat(d / 'etc/passwd').st_ino)


@unittest.skipUnless(os.environ.get('WSM_LIVE_TESTS') == '1' and os.geteuid() == 0 and shutil.which('useradd'),
                     'live PAM tests need root and WSM_LIVE_TESTS=1 (they create a temporary system user)')
class RealPam(unittest.TestCase):
    """REAL libpam + REAL /etc/shadow, using a throw-away user and a throw-away PAM service."""
    USER, SERVICE = 'wsmv8pam', 'wsm-v8-test'

    @classmethod
    def setUpClass(cls):
        subprocess.run(['useradd', '-M', '-s', '/usr/sbin/nologin', '-u', '59123', cls.USER], check=True)
        Path('/etc/pam.d', cls.SERVICE).write_text('auth required pam_unix.so\naccount required pam_unix.so\n')

    @classmethod
    def tearDownClass(cls):
        subprocess.run(['userdel', cls.USER], check=False)
        Path('/etc/pam.d', cls.SERVICE).unlink(missing_ok=True)

    def check(self, password):
        return subprocess.run(['python3', str(ASSETS / 'kali-pam-check.py'), '--user', self.USER, '--service', self.SERVICE],
                              input=password.encode() + b'\n', capture_output=True).returncode

    def test_account_tool_then_real_pam(self):
        # Provision with the V8 account tool (not chpasswd), then authenticate through libpam.
        subprocess.run(['python3', str(ASSETS / 'kali-account-state.py'), 'normalise', '--user', self.USER], check=True, capture_output=True)
        subprocess.run(['python3', str(ASSETS / 'kali-account-state.py'), 'set-hash', '--user', self.USER],
                       input=b'Correct-horse-9\n', check=True, capture_output=True)
        self.assertEqual(self.check('Correct-horse-9'), 0)
        self.assertEqual(self.check('wrong-password'), 1)

    def test_locked_account_refuses_even_with_right_password(self):
        subprocess.run(['usermod', '-L', self.USER], check=True)
        try:
            self.assertEqual(self.check('Correct-horse-9'), 1)
        finally:
            subprocess.run(['usermod', '-U', self.USER], check=True)


if __name__ == '__main__':
    unittest.main()
