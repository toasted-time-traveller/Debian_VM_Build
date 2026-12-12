"""Shell helpers, static audit, release resolver and audit report.

REAL: the shell scripts execute for real, parsers run on real files.
SIMULATED: systemctl/dpkg-statoverride/firefox/xdg-open/agent binaries are
fake executables placed first on PATH. Nothing here proves polkit works.
"""
import hashlib
import io
import json
import os
import stat
import subprocess
import tarfile
import tempfile
import textwrap
import unittest
import zipfile
from contextlib import redirect_stdout
from pathlib import Path
from unittest import mock

from v8support import ASSETS, load

audit = load('kali-audit')
report = load('kali-audit-report')
ghr = load('github-release')


def fake_bin(d, name, body):
    p = Path(d, name)
    p.write_text('#!/bin/sh\n' + body)
    p.chmod(0o755)
    return p


class SessionLauncher(unittest.TestCase):
    def run_launcher(self, conf, args, env_extra=None, tty=False):
        d = tempfile.mkdtemp()
        env = {'PATH': '/usr/bin:/bin', 'HOME': d}
        env.update(env_extra or {})
        # the script reads /etc/workstation-kali-auth.conf; copy with the path swapped for the test
        script = (ASSETS / 'kali-session-launch.sh').read_text().replace('/etc/workstation-kali-auth.conf', f'{d}/conf')
        Path(d, 'launch.sh').write_text(script)
        Path(d, 'conf').write_text(conf)
        return d, subprocess.run(['sh', f'{d}/launch.sh', *args], env=env, capture_output=True, text=True, stdin=subprocess.DEVNULL)

    def test_exit_status_is_preserved(self):
        _, r = self.run_launcher('AGENT=none\n', ['--', 'sh', '-c', 'exit 7'])
        self.assertEqual(r.returncode, 7)

    def test_agent_started_for_session_and_stopped_afterwards(self):
        d = tempfile.mkdtemp()
        marker = Path(d, 'agent-ran')
        agent = fake_bin(d, 'usr-agent', f'echo $$ > {marker}\nexec sleep 30\n')
        # AGENT_BIN must live under /usr/ in the real config; substitute for the test only
        script = (ASSETS / 'kali-session-launch.sh').read_text().replace('/etc/workstation-kali-auth.conf', f'{d}/conf').replace('case "$v" in /usr/*)', 'case "$v" in /*)')
        Path(d, 'launch.sh').write_text(script)
        Path(d, 'conf').write_text(f'AGENT=gui\nAGENT_BIN={agent}\nHELPER_MODE=setuid\n')
        r = subprocess.run(['sh', f'{d}/launch.sh', '--', 'sh', '-c', 'echo app-ran'], env={'PATH': '/usr/bin:/bin', 'HOME': d, 'DISPLAY': ':0', 'XDG_SESSION_ID': 'c9'},
                           capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=30)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('app-ran', r.stdout)
        self.assertIn('authentication agent running for session c9', r.stderr)
        pid = int(marker.read_text())
        try:
            state = Path(f'/proc/{pid}/stat').read_text().rsplit(') ', 1)[1].split()[0]
        except FileNotFoundError:
            state = 'gone'
        self.assertIn(state, ('gone', 'Z'))  # terminated (a zombie awaiting reaping by init also counts)

    def test_no_agent_without_display_or_session(self):
        _, r = self.run_launcher('AGENT=gui\nAGENT_BIN=/usr/bin/true\n', ['--', 'echo', 'hi'])
        self.assertEqual(r.stdout.strip(), 'hi')
        self.assertNotIn('agent running', r.stderr)

    def test_missing_logind_session_is_reported(self):
        _, r = self.run_launcher('AGENT=gui\nAGENT_BIN=/usr/bin/true\n', ['--', 'true'], {'DISPLAY': ':0'})
        self.assertIn('no logind session', r.stderr)

    def test_arguments_are_not_reinterpreted(self):
        _, r = self.run_launcher('AGENT=none\n', ['--', 'printf', '%s|', 'a b', '$(id)', ';x'])
        self.assertEqual(r.stdout, 'a b|$(id)|;x|')


class BrowserRouter(unittest.TestCase):
    def route(self, url):
        d = tempfile.mkdtemp()
        bindir = Path(d, 'bin'); bindir.mkdir()
        fake_bin(bindir, 'xdg-open', 'echo HOST "$@"\n')
        fake_bin(bindir, 'firefox-esr', 'echo CONTAINER "$@"\n')
        r = subprocess.run(['sh', str(ASSETS / 'kali-browser.sh'), url], env={'PATH': f'{bindir}:/usr/bin:/bin', 'HOME': d}, capture_output=True, text=True)
        return r.returncode, (r.stdout + r.stderr).strip()

    def test_public_to_host(self):
        self.assertTrue(self.route('https://www.exploit-db.com/')[1].startswith('HOST'))

    def test_local_stays_in_container_with_isolated_profile(self):
        for u in ('http://127.0.0.1:3000/ui', 'http://localhost:8080', 'http://192.168.0.5/', 'http://172.20.1.1/', 'http://[::1]:9/'):
            code, out = self.route(u)
            self.assertTrue(out.startswith('CONTAINER --no-remote --profile'), (u, out))
            self.assertIn('workstation-firefox-profile', out)

    def test_hostile_input_refused(self):
        for u in ('file:///etc/shadow', '-profile', 'https://u:p@h.example/', 'https://x.example/`id`', 'javascript:alert(1)', ''):
            self.assertNotEqual(self.route(u)[0], 0, u)


class HelperMode(unittest.TestCase):
    def setUp(self):
        self.d = Path(tempfile.mkdtemp())
        self.helper = self.d / 'polkit-agent-helper-1'
        self.helper.write_text('x'); self.helper.chmod(0o755)
        self.log = self.d / 'log'
        bindir = self.d / 'bin'; bindir.mkdir()
        fake_bin(bindir, 'systemctl', f'echo "systemctl $@" >> {self.log}\ncase "$1" in is-enabled) echo disabled;; is-active) echo inactive;; esac\nexit 0\n')
        fake_bin(bindir, 'dpkg-statoverride', f'echo "statoverride $@" >> {self.log}\ncase "$1" in --list) exit 1;; esac\nexit 0\n')
        self.env = {'PATH': f'{bindir}:/usr/bin:/bin', 'WSM_HELPER': str(self.helper), 'WSM_STATE': str(self.d / 'state')}

    def run_mode(self, mode):
        return subprocess.run(['sh', str(ASSETS / 'kali-helper-mode.sh'), mode], env=self.env, capture_output=True, text=True)

    def test_setuid_masks_socket_records_override_and_sets_bit(self):
        r = self.run_mode('setuid')
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(oct(self.helper.stat().st_mode & 0o7777), '0o4755')
        log = self.log.read_text()
        self.assertIn('systemctl mask polkit-agent-helper.socket', log)
        self.assertIn('statoverride --update --add root root 4755', log)
        self.assertIn('HELPER_MODE=setuid', r.stdout)

    def test_rollback_restores_previous_permissions(self):
        self.run_mode('setuid')
        r = self.run_mode('rollback')
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(oct(self.helper.stat().st_mode & 0o7777), '0o755')
        self.assertIn('systemctl unmask polkit-agent-helper.socket', self.log.read_text())

    def test_socket_mode_enables_socket_without_setuid(self):
        r = self.run_mode('socket')
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(oct(self.helper.stat().st_mode & 0o7777), '0o755')
        self.assertIn('systemctl start polkit-agent-helper.socket', self.log.read_text())


class StaticAudit(unittest.TestCase):
    CTX = {'conf': {}, 'caps': {'net_raw'}, 'polkitd': 'active', 'service': lambda u: 'inactive'}

    def entry(self, body, name='Sample'):
        d = Path(tempfile.mkdtemp())
        p = d / 'a.desktop'
        p.write_text(f'[Desktop Entry]\nType=Application\nName={name}\nTerminal=false\n{body}\n')
        return p

    def test_invalid_entries(self):
        d = Path(tempfile.mkdtemp()); p = d / 'bad.desktop'; p.write_text('not an ini')
        self.assertEqual(audit.audit(p, self.CTX)[3], 'invalid')
        self.assertEqual(audit.audit(self.entry('Exec='), self.CTX)[3], 'invalid')

    def test_missing_executable(self):
        row = audit.audit(self.entry('Exec=definitely-not-installed-xyz'), self.CTX)
        self.assertEqual(row[3], 'missing-dependencies'); self.assertIn('missing-executable', row[4])

    def test_polkit_direct_wrapper_and_session_agent_requirement(self):
        d = Path(tempfile.mkdtemp())
        wrapper = fake_bin(d, 'ettercap-pkexec', 'exec pkexec --disable-internal-agent ettercap "$@"\n')
        row = audit.audit(self.entry(f'Exec={wrapper} -G'), self.CTX)
        # No session agent configured yet: reported as a missing authentication component, not as "fine".
        self.assertEqual(row[3], 'missing-dependencies')
        for f in ('polkit-indirect', 'needs-session-agent', 'auth-unverified', 'missing-auth-component:session-agent'):
            self.assertIn(f, row[4])
        configured = audit.audit(self.entry(f'Exec={wrapper} -G'), dict(self.CTX, conf={'AGENT': 'gui', 'HELPER_MODE': 'setuid'}))
        self.assertEqual(configured[3], 'authorization-required')

    def test_authentication_flags_clear_once_configured(self):
        ctx = dict(self.CTX, conf={'AGENT': 'gui', 'HELPER_MODE': 'setuid'})
        row = audit.audit(self.entry('Exec=pkexec --disable-internal-agent /bin/true'), ctx)
        self.assertNotIn('auth-unverified', row[4]); self.assertNotIn('missing-auth-component:session-agent', row[4])

    def test_hardware_and_container_limits(self):
        row = audit.audit(self.entry('Exec=sh -c "wireshark"'), dict(self.CTX, caps=set()))
        self.assertIn('hardware:raw-network-capture', row[4]); self.assertIn('container-limit:no-net_raw', row[4])
        self.assertEqual(row[3], 'hardware-dependent')

    def test_browser_classification(self):
        self.assertIn('browser:public-url', audit.audit(self.entry('Exec=sh -c "firefox https://www.exploit-db.com"'), self.CTX)[4])
        self.assertIn('browser:local-url', audit.audit(self.entry('Exec=sh -c "firefox http://127.0.0.1:3000/ui"'), self.CTX)[4])

    def test_audit_never_executes_wrapper(self):
        d = Path(tempfile.mkdtemp()); flag = d / 'ran'
        w = fake_bin(d, 'danger', f'touch {flag}\n')
        audit.audit(self.entry(f'Exec={w}'), self.CTX)
        self.assertFalse(flag.exists())

    def test_duplicates_flagged_in_listing(self):
        d = Path(tempfile.mkdtemp())
        for i in (1, 2):
            (d / f'{i}.desktop').write_text('[Desktop Entry]\nType=Application\nName=Same Tool\nExec=/bin/true\n')
        buf = io.StringIO()
        with redirect_stdout(buf), mock.patch.object(audit, 'service_state', return_value='active'):
            audit.main((str(d),))
        self.assertIn('duplicate-name', buf.getvalue())


class AuditReport(unittest.TestCase):
    def test_logs_promote_and_demote_entries(self):
        d = Path(tempfile.mkdtemp()); logs = d / 'logs'; logs.mkdir()
        (logs / 'a.log').write_text('Target: /a.desktop\nExit code: 0\n')
        (logs / 'b.log').write_text('Target: /b.desktop\nError executing command as another user: No authentication agent found.\nExit code: 1\n')
        tsv = 'desktop\tname\tterminal\tstatus\tflags\tdetail\n/a.desktop\tA\tfalse\tstructurally-valid\t-\t-\n/b.desktop\tB\tfalse\tauthorization-required\tpolkit-direct\t-\n/c.desktop\tC\tfalse\tstructurally-valid\t-\t-\n'
        buf = io.StringIO()
        with mock.patch.object(report.sys, 'stdin', io.StringIO(tsv)), mock.patch.object(report.sys, 'argv', ['x', '--logs', str(logs)]), redirect_stdout(buf):
            self.assertEqual(report.main(), 0)
        out = buf.getvalue()
        self.assertRegex(out, r'Confirmed working[^\n]*: 1\n\s+A')
        self.assertRegex(out, r'Authentication failures[^\n]*: 1\n\s+B')
        self.assertRegex(out, r'NOT live-tested[^\n]*: 1\n\s+C')


class ReleaseResolver(unittest.TestCase):
    def fixture(self, assets):
        p = Path(tempfile.mkdtemp(), 'rel.json'); p.write_text(json.dumps({'tag_name': 'v1.2.3', 'assets': assets})); return str(p)

    def asset(self, name, digest=None):
        a = {'name': name, 'browser_download_url': f'https://github.com/o/r/releases/download/v1.2.3/{name}', 'size': 1}
        if digest: a['digest'] = digest
        return a

    def test_uses_github_digest(self):
        f = self.fixture([self.asset('tool_Linux_amd64.tar.gz', 'sha256:' + 'a' * 64)])
        info = ghr.resolve('o/r', r'^tool_Linux_amd64\.tar\.gz$', f)
        self.assertEqual(info['sha256'], 'a' * 64)

    def test_uses_checksum_file(self):
        f = self.fixture([self.asset('tool.zip'), self.asset('checksums.txt')])
        info = ghr.resolve('o/r', r'^tool\.zip$', f, fetch_text=lambda url: ('b' * 64) + '  tool.zip\n')
        self.assertEqual(info['sha256'], 'b' * 64)

    def test_fails_closed_without_verifiable_digest(self):
        for assets in ([self.asset('tool.zip')], []):
            with self.assertRaises(ghr.Refused):
                ghr.resolve('o/r', r'tool\.zip', self.fixture(assets))

    def test_ambiguous_pattern_refused(self):
        f = self.fixture([self.asset('a.zip', 'sha256:' + 'c' * 64), self.asset('b.zip', 'sha256:' + 'c' * 64)])
        with self.assertRaises(ghr.Refused):
            ghr.resolve('o/r', r'\.zip$', f)

    def test_non_github_urls_refused(self):
        with self.assertRaises(ghr.Refused):
            ghr.https_get('https://evil.example/x')
        with self.assertRaises(ghr.Refused):
            ghr.https_get('http://github.com/x')

    def test_hash_mismatch_refused_and_nothing_written(self):
        info = {'name': 'x.bin', 'url': 'https://github.com/o/r/x.bin', 'sha256': '0' * 64}
        d = Path(tempfile.mkdtemp())
        with mock.patch.object(ghr, 'https_get', return_value=b'payload'):
            with self.assertRaises(ghr.Refused):
                ghr.fetch(info, d)
        self.assertEqual(list(d.iterdir()), [])
        with mock.patch.object(ghr, 'https_get', return_value=b'payload'):
            info['sha256'] = hashlib.sha256(b'payload').hexdigest()
            self.assertEqual(ghr.fetch(info, d).read_bytes(), b'payload')

    def test_extraction_rejects_traversal_and_escaping_links(self):
        d = Path(tempfile.mkdtemp())
        z = d / 'evil.zip'
        with zipfile.ZipFile(z, 'w') as zf:
            zf.writestr('../escape.txt', 'x')
        with self.assertRaises(ghr.Refused):
            ghr.safe_extract(z, d / 'out')
        t = d / 'evil.tar'
        with tarfile.open(t, 'w') as tf:
            info = tarfile.TarInfo('link'); info.type = tarfile.SYMTYPE; info.linkname = '/etc/passwd'; tf.addfile(info)
        with self.assertRaises(ghr.Refused):
            ghr.safe_extract(t, d / 'out2')

    def test_zip_extraction_keeps_executable_bit(self):
        d = Path(tempfile.mkdtemp()); z = d / 'ok.zip'
        with zipfile.ZipFile(z, 'w') as zf:
            i = zipfile.ZipInfo('pkg/run'); i.external_attr = 0o755 << 16; zf.writestr(i, '#!/bin/sh\n')
        ghr.safe_extract(z, d / 'o')
        self.assertTrue(os.access(d / 'o/pkg/run', os.X_OK))


class LauncherIntegration(unittest.TestCase):
    def test_shell_context_uses_session_launcher_and_router(self):
        launch = load('kali-desktop-launch')
        self.assertIn('kali-session-launch.sh', launch.SHELL_CONTEXT)
        self.assertIn('kali-browser.sh', launch.SHELL_CONTEXT)
        self.assertIn('exec "$@"', launch.SHELL_CONTEXT)  # plain fallback preserved

    def test_authentication_hints(self):
        launch = load('kali-desktop-launch')
        self.assertIn('--repair-kali-auth', launch.authentication_hint('No authentication agent found'))
        self.assertIn('--verify-kali-auth', launch.authentication_hint('Error executing command as another user: Not authorized'))
        self.assertEqual(launch.authentication_hint('fine'), '')


if __name__ == '__main__':
    unittest.main()
