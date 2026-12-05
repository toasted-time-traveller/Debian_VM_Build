import os
from pathlib import Path
import subprocess
import tempfile
import unittest

HELPER = Path(__file__).resolve().parents[1] / 'engine/assets/kali-set-password.sh'

class PasswordTests(unittest.TestCase):
    def run_fixture(self, mismatch=False):
        with tempfile.TemporaryDirectory() as tmp:
            d = Path(tmp)
            scripts = {
                'openssl': '#!/bin/sh\nread -r password\n[ "$password" = "test secret:123" ] || exit 2\nprintf \'$6$fixture$hash\\n\'\n',
                'chpasswd': '#!/bin/sh\n[ "$1" = -e ] || exit 2\ncat > "$FIXTURE/shadow"\n',
                'getent': '#!/bin/sh\n' + ('printf \'anon:wrong\\n\'\n' if mismatch else 'cat "$FIXTURE/shadow"\n'),
            }
            for name, script in scripts.items():
                path = d/name; path.write_text(script); path.chmod(0o700)
            env = dict(os.environ, PATH=str(d)+':'+os.environ['PATH'], FIXTURE=tmp)
            result = subprocess.run(['/bin/sh',str(HELPER),'anon'],input='test secret:123\n',text=True,capture_output=True,env=env)
            self.assertNotIn('test secret:123',result.stdout+result.stderr)
            self.assertNotIn('$6$fixture$hash',result.stdout+result.stderr)
            return result.returncode
    def test_verified_hash(self): self.assertEqual(self.run_fixture(),0)
    def test_mismatched_hash(self): self.assertNotEqual(self.run_fixture(True),0)
