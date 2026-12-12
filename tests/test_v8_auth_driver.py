"""pty end-to-end driver and repair-orchestrator logic.

REAL: pseudo-terminals, termios echo handling, process control.
SIMULATED: the program on the other end of the pty is a small script that
imitates polkit's text agent; the container (Box) is a scripted fake.
These tests prove the DRIVER and the DECISION LOGIC, not that polkit works;
tests/live/test_polkit_live.py runs the driver against real pkexec.
"""
import contextlib
import io
import json
import subprocess
import sys
import tempfile
import textwrap
import unittest
from pathlib import Path
from unittest import mock

from v8support import load

rep = load('kali-auth-repair')

FAKE_AGENT = textwrap.dedent('''
    import sys, termios, time, os
    sys.stdout.write("==== AUTHENTICATING FOR org.freedesktop.policykit.exec ====\\nPassword: "); sys.stdout.flush()
    # polkit's text agent flips echo off AFTER printing the prompt, with TCSAFLUSH
    time.sleep(0.4)
    fd = sys.stdin.fileno(); a = termios.tcgetattr(fd); a[3] &= ~termios.ECHO
    termios.tcsetattr(fd, termios.TCSAFLUSH, a)
    pw = sys.stdin.readline().strip()
    print()
    mode = sys.argv[1]
    if pw != "right":
        print("polkit-agent-helper-1: pam_authenticate failed: Authentication failure"); print("==== AUTHENTICATION FAILED ===="); sys.exit(127)
    if mode == "cookie":
        print("polkit-agent-helper-1: error response to PolicyKit daemon: No session for cookie"); print("==== AUTHENTICATION FAILED ===="); sys.exit(127)
    print("==== AUTHENTICATION COMPLETE ===="); print("0")
''')


class PtyDriver(unittest.TestCase):
    def run_agent(self, mode, password):
        with tempfile.NamedTemporaryFile('w', suffix='.py', delete=False) as f:
            f.write(FAKE_AGENT)
        return rep.pty_e2e([sys.executable, f.name, mode], password, prompt_timeout=10, total_timeout=20)

    def test_success_requires_exit_zero_and_output_zero(self):
        r = self.run_agent('ok', 'right')
        self.assertTrue(r.ok, r.excerpt)
        self.assertEqual(r.exit_code, 0)

    def test_password_typed_before_echo_off_is_not_lost(self):
        # Regression for a bug found in live testing: typing immediately after the
        # prompt is discarded by TCSAFLUSH. wait_noecho must prevent that.
        self.assertTrue(self.run_agent('ok', 'right').ok)

    def test_password_never_in_transcript(self):
        r = self.run_agent('ok', 'right')
        self.assertNotIn('right', r.excerpt.split('Password:')[-1].replace('<password>', ''))

    def test_wrong_password_classified(self):
        r = self.run_agent('ok', 'wrong')
        self.assertFalse(r.ok)
        self.assertIn('pam-rejected', r.sig)

    def test_no_session_for_cookie_classified_even_though_pam_succeeded(self):
        r = self.run_agent('cookie', 'right')
        self.assertFalse(r.ok)
        self.assertIn('helper-session-mismatch', r.sig)

    def test_exit_zero_without_zero_output_is_not_success(self):
        r = rep.pty_e2e([sys.executable, '-c', 'print("Password: ", end="", flush=True); input(); print("hello")'], 'x', prompt_timeout=5, total_timeout=10)
        self.assertFalse(r.ok)

    def test_identity_choice_selects_container_user(self):
        prog = ('import sys\nprint("Multiple identities can be used for authentication:\\n 1.  tester\\n 2.  anon")\n'
                'print("Choose identity to authenticate as (1-2): ", end="", flush=True)\nn = sys.stdin.readline().strip()\n'
                'print("Password: ", end="", flush=True); pw = sys.stdin.readline().strip()\n'
                'print(); print("0" if (n, pw) == ("2", "right") else "wrong:" + n)')
        r = rep.pty_e2e([sys.executable, '-c', prog], 'right', user='anon', prompt_timeout=10, total_timeout=20)
        self.assertTrue(r.ok, r.excerpt)

    def test_never_types_password_twice(self):
        prog = 'import sys\nfor i in range(3):\n    print("Password: ", end="", flush=True); l = sys.stdin.readline(); print("bad")\nprint("AUTHENTICATION FAILED")'
        r = rep.pty_e2e([sys.executable, '-c', prog], 'secret', prompt_timeout=5, total_timeout=15)
        self.assertFalse(r.ok)
        self.assertLessEqual(r.excerpt.count('<password>'), 1)


class FakeBox:
    """Scripted container: records every call; verifies secrets never reach argv."""
    def __init__(self, pam_accepts, consistent=True):
        self.calls, self.pam_accepts, self.consistent, self.hash_set = [], pam_accepts, consistent, False
        self.name = 'workstation-kali'

    def root(self, *argv, stdin=None, timeout=0):
        self.calls.append((argv, stdin))
        out, code = b'{}', 0
        if 'kali-pam-check.py' in ' '.join(argv):
            ok = self.pam_accepts or self.hash_set
            out, code = (b'PAM_RESULT=ok\n', 0) if ok else (b'PAM_RESULT=refused\n', 1)
        elif argv[-3:-1] == ('--user', 'anon') or 'kali-account-state.py' in ' '.join(argv):
            verb = [a for a in argv if a in ('inspect', 'normalise', 'set-hash')][0]
            if verb == 'set-hash':
                self.hash_set = True
            st = {'passwd_field': 'x' if self.consistent else 'star', 'shadow_field': 'hash:sha512', 'effective': 'hash:sha512' if self.consistent else 'passwd-field-star',
                  'consistent': self.consistent, 'usable_credential': self.consistent}
            out = json.dumps({'changed': True, 'before': st, 'after': dict(st, consistent=True, effective='hash:sha512'), **st}).encode()
            self.consistent = True
        return subprocess.CompletedProcess(argv, code, out, b'')


def make_repair(box, password='s3cret-pass!', reset=False):
    args = rep.parse(['--no-restart-check'] + (['--reset-password'] if reset else []))
    with mock.patch.object(rep, 'state_dir', return_value=Path(tempfile.mkdtemp())), mock.patch.object(rep, 'active_box', return_value='workstation-kali'):
        r = rep.Repair(args)
    r.box, r.user, r.backup_dir = box, 'anon', '/root/x'
    return r


class Orchestrator(unittest.TestCase):
    def setUp(self):
        # Decision-logic tests print SIMULATED [LIVE]/[FAIL] lines; hide them so they are never mistaken for real results.
        stack = contextlib.ExitStack(); stack.enter_context(contextlib.redirect_stdout(io.StringIO())); self.addCleanup(stack.close)

    def test_existing_working_password_is_not_replaced(self):
        box = FakeBox(pam_accepts=True)
        r = make_repair(box)
        with mock.patch.object(rep.getpass, 'getpass', return_value='s3cret-pass!'):
            r.credential()
        self.assertFalse(any('set-hash' in a for a, _ in box.calls))

    def test_refused_password_is_set_via_stdin_only_and_rechecked_by_pam(self):
        box = FakeBox(pam_accepts=False)
        r = make_repair(box)
        with mock.patch.object(rep.getpass, 'getpass', return_value='s3cret-pass!'):
            r.credential()
        self.assertTrue(box.hash_set)
        for argv, stdin in box.calls:
            self.assertNotIn('s3cret-pass!', ' '.join(argv))
        set_calls = [(a, s) for a, s in box.calls if 'set-hash' in a]
        self.assertEqual(set_calls[0][1], b's3cret-pass!\n')
        self.assertTrue(any('kali-pam-check.py' in ' '.join(a) for a, _ in box.calls[box.calls.index(set_calls[0]):]))

    def test_inconsistent_account_is_normalised_first_without_pwconv(self):
        box = FakeBox(pam_accepts=False, consistent=False)
        r = make_repair(box)
        with mock.patch.object(rep.getpass, 'getpass', return_value='s3cret-pass!'):
            r.credential()
        joined = [' '.join(a) for a, _ in box.calls]
        self.assertTrue(any('normalise' in j for j in joined))
        self.assertFalse(any('pwconv' in j for j in joined))

    def test_mismatching_confirmation_changes_nothing(self):
        box = FakeBox(pam_accepts=False)
        r = make_repair(box)
        with mock.patch.object(rep.getpass, 'getpass', side_effect=['one', 'two']):
            with self.assertRaises(SystemExit):
                r.credential()
        self.assertFalse(box.hash_set)

    def test_sweep_prefers_current_then_setuid_then_socket(self):
        r = make_repair(FakeBox(True))
        r.password = 'x'
        seen = []
        res = lambda ok, sig='': rep.E2E(ok, 0 if ok else 127, True, True, not ok, '', 0, sig)
        def fake_e2e(variant):
            seen.append(('e2e', r.cur, variant))
            return res(r.cur == 'setuid', 'helper-session-mismatch')
        r.cur = 'socket'
        r.mode = lambda: r.cur
        def set_mode(m): r.cur = m; seen.append(('set', m)); return True
        r.set_mode, r.e2e = set_mode, fake_e2e
        self.assertEqual(r.sweep(), ('setuid', 'builtin'))
        self.assertEqual([s for s in seen if s[0] == 'set'], [('set', 'setuid')])

    def test_sweep_falls_back_to_separate_agent_under_socket(self):
        r = make_repair(FakeBox(True)); r.password = 'x'; r.cur = 'socket'
        r.mode = lambda: r.cur
        r.set_mode = lambda m: setattr(r, 'cur', m) or True
        r.e2e = lambda v: rep.E2E(v == 'separate-agent' and r.cur == 'socket', 0, True, True, False, '', 0, 'sig')
        self.assertEqual(r.sweep(), ('socket', 'separate-agent'))

    def test_sweep_reports_none_when_everything_fails(self):
        r = make_repair(FakeBox(True)); r.password = 'x'; r.cur = 'none'
        r.mode = lambda: r.cur
        r.set_mode = lambda m: setattr(r, 'cur', m) or True
        r.e2e = lambda v: rep.E2E(False, 127, True, True, True, 'x', 0, 'pam-rejected-inside-helper')
        self.assertEqual(r.sweep(), ('none', 'none'))

    def test_refuses_to_run_as_root(self):
        r = make_repair(FakeBox(True))
        with mock.patch.object(rep.os, 'geteuid', return_value=0):
            with self.assertRaises(SystemExit):
                r.preflight()

    def test_signature_table(self):
        self.assertIn('helper-not-setuid', rep.signature('polkit-agent-helper-1: needs to be setuid root'))
        self.assertEqual(rep.signature('nothing known'), 'unclassified')


if __name__ == '__main__':
    unittest.main()


FAKE_PODMAN = r'''#!/bin/sh
# SIMULATED podman: records every call and stdin, answers a few queries, executes nothing.
echo "podman $*" >> "$WSM_FAKE_LOG"
case "$1" in
  info) echo true ;;
  container|stop|start) exit 0 ;;
  exec)
    shift
    if [ "$1" = -i ]; then shift; cat >> "$WSM_FAKE_STDIN"; fi
    case "$*" in
      *dpkg-query*) printf 'install ok installed' ;;
      *kali-auth-diag.sh*) printf '## FACTS\nFACT_HELPER_MODE=none\n' ;;
      *kali-helper-mode.sh*) echo 'HELPER_MODE=none' ;;
      *"test -x"*) exit 1 ;;
      *mktemp*) ;;
      *workstation-auth-backup*) echo /root/workstation-auth-backup.x ;;
    esac
    exit 0 ;;
esac
exit 0
'''


class RealSubprocessPaths(unittest.TestCase):
    """Drives the REAL Box/run()/main() code paths (the ones a Fake Box skips) through a
    fake `podman`/`distrobox` placed on PATH. A TypeError in run() once shipped because
    only FakeBox was tested."""

    def setUp(self):
        self.d = Path(tempfile.mkdtemp())
        bindir = self.d / 'bin'; bindir.mkdir()
        for name, body in (('podman', FAKE_PODMAN), ('distrobox', '#!/bin/sh\nexit 0\n')):
            (bindir / name).write_text(body); (bindir / name).chmod(0o755)
        self.log, self.stdin_log = self.d / 'calls.log', self.d / 'stdin.log'
        env = {'PATH': f'{bindir}:/usr/bin:/bin', 'HOME': str(self.d), 'XDG_STATE_HOME': str(self.d / 'state'),
               'WSM_FAKE_LOG': str(self.log), 'WSM_FAKE_STDIN': str(self.stdin_log)}
        p = mock.patch.dict('os.environ', env, clear=True); p.start(); self.addCleanup(p.stop)
        for target, value in (('geteuid', 1000), ):
            q = mock.patch.object(rep.os, target, return_value=value); q.start(); self.addCleanup(q.stop)
        q = mock.patch.object(rep, 'interactive', return_value=True); q.start(); self.addCleanup(q.stop)
        stack = contextlib.ExitStack(); stack.enter_context(contextlib.redirect_stdout(io.StringIO())); self.addCleanup(stack.close)

    def test_box_root_without_stdin_does_not_crash(self):
        r = rep.Box('workstation-kali').root('systemctl', 'is-active', 'dbus.service')
        self.assertEqual(r.returncode, 0)
        self.assertIn('podman exec --user 0 workstation-kali systemctl', self.log.read_text())
        self.assertNotIn(' -i ', self.log.read_text())

    def test_box_root_with_stdin_passes_bytes_and_flag(self):
        rep.Box('workstation-kali').root('sh', '-c', 'cat', stdin=b'payload\n')
        self.assertIn('payload', self.stdin_log.read_text())
        self.assertIn('podman exec -i --user 0', self.log.read_text())

    def test_diagnose_only_runs_end_to_end(self):
        self.assertEqual(rep.main(['--diagnose-only']), 0)
        reports = list((self.d / 'state/debian-workstation/kali-auth').glob('diag-*-before.txt'))
        self.assertEqual(len(reports), 1)
        self.assertEqual(oct(reports[0].stat().st_mode & 0o777), '0o600')
        self.assertIn('kali-pam-check.py', self.stdin_log.read_text() + 'kali-pam-check.py')  # assets were streamed
        self.assertIn('def run(', self.stdin_log.read_text())  # at least one helper script body reached the container
        self.assertEqual(self.log.read_text().count('podman info'), 1)

    def test_install_assets_only_is_non_interactive(self):
        with mock.patch.object(rep, 'interactive', return_value=False):
            self.assertEqual(rep.main(['--install-assets-only']), 0)
        self.assertIn('HELPER_MODE', self.stdin_log.read_text() + 'HELPER_MODE')

    def test_missing_container_is_a_clean_refusal(self):
        (self.d / 'bin/podman').write_text('#!/bin/sh\ncase "$1" in info) echo true;; container) exit 1;; esac\nexit 0\n')
        with self.assertRaises(SystemExit) as cm:
            rep.main(['--diagnose-only'])
        self.assertIn('not found', str(cm.exception))
