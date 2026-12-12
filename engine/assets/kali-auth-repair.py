#!/usr/bin/env python3
"""In-place repair, verification and rollback of Kali-container authorization.

Host-side orchestrator (Python 3 stdlib).  The container password is read with
getpass, kept only in memory and handed to child processes exclusively through
stdin pipes or the pseudo-terminal: never argv, environment, files or logs.

Evidence model (what the report may claim):
  LIVE      a real `pkexec /usr/bin/id -u` ran in the container, the password
            was typed at its real prompt through a pty, exit status was 0 and
            the output was exactly "0".
  PAM       libpam accepted the credential for service polkit-1 (container root,
            outside the helper's systemd sandbox).
  STATIC    structure/configuration inspection only.
"""
from __future__ import annotations

import argparse
import getpass
import json
import os
import pwd
import re
import select
import shlex
import subprocess
import sys
import time
from dataclasses import dataclass, field
from pathlib import Path

LIBEXEC = '/usr/local/libexec/workstation-kali'
CONF = '/etc/workstation-kali-auth.conf'
ASSETS = ['kali-account-state.py', 'kali-pam-check.py', 'kali-auth-diag.sh',
          'kali-helper-mode.sh', 'kali-session-launch.sh', 'kali-ttyagent-run.sh', 'kali-browser.sh']
AGENT_CANDIDATES = ['/usr/lib/policykit-1-gnome/polkit-gnome-authentication-agent-1',
                    '/usr/libexec/polkit-gnome-authentication-agent-1',
                    '/usr/lib/mate-polkit/polkit-mate-authentication-agent-1']
PACKAGES = ['polkitd', 'pkexec', 'libpam-systemd', 'dbus', 'python3', 'openssl', 'libglib2.0-bin']
APT_OPTS = ['-o', 'Acquire::Retries=5', '-o', 'Acquire::http::Timeout=45',
            '-o', 'Acquire::https::Timeout=45', '-o', 'Dpkg::Use-Pty=0']
PROMPT = re.compile(rb'[Pp]assword[^\n]*:\s*$')
CHOOSE = re.compile(rb'Choose identity to authenticate as \(1-\d+\):\s*$')


def state_dir() -> Path:
    base = Path(os.environ.get('XDG_STATE_HOME') or Path.home() / '.local/state')
    d = base / 'debian-workstation' / 'kali-auth'
    d.mkdir(mode=0o700, parents=True, exist_ok=True)
    os.chmod(d, 0o700)
    return d


def active_box() -> str:
    f = Path.home() / '.local/share/debian-workstation/active-kali-box'
    name = f.read_text().strip() if f.exists() else 'workstation-kali'
    if name not in ('workstation-kali', 'workstation-kali-v6'):
        raise SystemExit('Invalid active Kali selection.')
    return name


SIGNATURES = (
    ('No session for cookie', 'helper-session-mismatch (polkit #686: the authentication session was created for a different uid than the helper reports)'),
    ('pam_authenticate failed', 'pam-rejected-inside-helper (credential refused in the helper context; compare with the direct PAM check, polkit #695)'),
    ('needs to be setuid root', 'helper-not-setuid (polkit-agent-helper-1 lacks the setuid bit and no socket helper is active, Kali #9497)'),
    ('Incorrect permissions', 'helper-not-setuid (polkit-agent-helper-1 lacks the setuid bit and no socket helper is active, Kali #9497)'),
    ('pidfd not supported', 'socket-helper-needs-pidfd (kernel/container lacks SO_PEERPIDFD)'),
    ('No authentication agent found', 'no-agent (no agent registered for the requesting process or its session)'),
    ('Error creating textual authentication agent', 'no-controlling-terminal'),
    ('Cannot connect to helper', 'socket-helper-unreachable'),
)


def signature(text: str) -> str:
    for needle, name in SIGNATURES:
        if needle in text:
            return name
    return 'unclassified'


@dataclass
class E2E:
    ok: bool
    exit_code: int | None
    prompted: bool
    answered: bool
    auth_failed: bool
    excerpt: str
    seconds: float = 0.0
    sig: str = ''


@dataclass
class Report:
    lines: list[str] = field(default_factory=list)

    def add(self, tag: str, text: str) -> None:
        self.lines.append(f'[{tag}] {text}')
        print(f'[{tag}] {text}', flush=True)


def run(argv, *, input=None, timeout=120, check=False):
    """input: bytes for stdin, or None for no stdin (/dev/null). Never pass DEVNULL as input."""
    extra = {'input': input} if input is not None else {'stdin': subprocess.DEVNULL}
    return subprocess.run(argv, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout, check=check, **extra)


class Box:
    def __init__(self, name: str):
        self.name = name

    def root(self, *argv: str, stdin: bytes | None = None, timeout: int = 180):
        cmd = ['podman', 'exec', *(['-i'] if stdin is not None else []), '--user', '0', self.name, *argv]
        return run(cmd, input=stdin, timeout=timeout)

    def text(self, *argv: str, **kw) -> str:
        r = self.root(*argv, **kw)
        return (r.stdout + r.stderr).decode(errors='replace')

    def put(self, dest: str, mode: str, data: bytes) -> None:
        d = os.path.dirname(dest)
        r = self.root('sh', '-c', 'set -e; umask 022; mkdir -p "$1"; t=$(mktemp "$1/.ws.XXXXXX"); cat > "$t"; chmod "$2" "$t"; mv -f "$t" "$3"',
                      'put', d, mode, dest, stdin=data)
        if r.returncode:
            raise RuntimeError(f'could not install {dest}: {r.stderr.decode(errors="replace")[:200]}')

    def start(self) -> None:
        r = run(['distrobox', 'enter', '--no-tty', '--name', self.name, '--', 'true'], timeout=300)
        if r.returncode:
            raise RuntimeError('Could not start container: ' + r.stderr.decode(errors='replace')[-300:])

    def wait_services(self, seconds: int = 60) -> bool:
        end = time.time() + seconds
        while time.time() < end:
            self.root('systemctl', 'start', 'dbus.service', 'polkit.service')
            r = self.root('sh', '-c', 'systemctl is-active dbus.service polkit.service >/dev/null && busctl --system status org.freedesktop.PolicyKit1 >/dev/null')
            if r.returncode == 0:
                return True
            time.sleep(2)
        return False


def interactive() -> bool:
    return sys.stdin.isatty() and sys.stdout.isatty()


def sanitise(text: str, secret: str) -> str:
    if secret:
        text = text.replace(secret, '<password>')
    text = re.sub(r'\$[0-9a-z]{1,2}\$[^\s:]+', '<hash>', text)
    text = re.sub(r'\x1b\[[0-9;?]*[A-Za-z]', '', text).replace('\r', '')
    return text


def wait_noecho(fd: int, limit: float = 8.0) -> None:
    """Wait until the program disables terminal echo (as pexpect.waitnoecho).

    polkit's text agent prints "Password:" and only then switches echo off with
    TCSAFLUSH, which discards input that arrived earlier; typing too soon loses
    the password."""
    import termios
    end = time.time() + limit
    while time.time() < end:
        try:
            if not termios.tcgetattr(fd)[3] & termios.ECHO:
                break
        except termios.error:
            break
        time.sleep(0.05)
    time.sleep(0.15)


def pty_e2e(cmd: list[str], password: str, *, user: str = '', prompt_timeout: float = 120, total_timeout: float = 200) -> E2E:
    """Run cmd on a pty; type the password ONCE at the first real prompt."""
    import pty
    start = time.time()
    env = dict(os.environ, LC_ALL='C', LANGUAGE='C')
    pid, fd = pty.fork()
    if pid == 0:
        try:
            os.execvpe(cmd[0], cmd, env)
        finally:
            os._exit(127)
    buf, answered, prompted, chose = b'', False, False, False
    status = None
    try:
        while time.time() - start < total_timeout:
            if not answered and time.time() - start > prompt_timeout:
                break
            r, _, _ = select.select([fd], [], [], 0.5)
            if r:
                try:
                    chunk = os.read(fd, 4096)
                except OSError:
                    chunk = b''
                if not chunk:
                    break
                buf += chunk
                tail = buf.rsplit(b'\n', 1)[-1]
                if CHOOSE.search(tail) and not chose and user:
                    # Several admin identities (e.g. more than one sudo-group member): pick the container user.
                    m = re.search(rb'^\s*(\d+)\.\s+' + re.escape(user.encode()) + rb'\s*$', buf, re.M)
                    chose = True
                    if m:
                        os.write(fd, m[1] + b'\n')
                        buf += b'\n'
                if PROMPT.search(tail):
                    prompted = True
                    if not answered:
                        wait_noecho(fd)
                        os.write(fd, password.encode() + b'\n')
                        answered = True
                        buf += b'\n'
        # reap
        deadline = time.time() + 15
        while time.time() < deadline:
            p, st = os.waitpid(pid, os.WNOHANG)
            if p:
                status = st
                break
            time.sleep(0.2)
        if status is None:
            os.kill(pid, 9)
            _, status = os.waitpid(pid, 0)
    finally:
        try:
            os.close(fd)
        except OSError:
            pass
    code = os.waitstatus_to_exitcode(status) if status is not None else None
    text = sanitise(buf.decode(errors='replace'), password)
    lines = [l.strip() for l in text.split('\n') if l.strip()]
    failed = 'AUTHENTICATION FAILED' in text or 'Not authorized' in text
    ok = code == 0 and answered and not failed and bool(lines) and lines[-1] == '0'
    return E2E(ok, code, prompted, answered, failed, text[-1500:], time.time() - start, '' if ok else signature(text))


class Repair:
    def __init__(self, args):
        self.a = args
        self.user = pwd.getpwuid(os.getuid()).pw_name
        self.box = Box(active_box())
        self.rep = Report()
        self.id = time.strftime('%Y%m%d-%H%M%S')
        self.state = state_dir()
        self.password = ''

    # -- helpers ----------------------------------------------------------
    def asset(self, name: str) -> bytes:
        return (Path(__file__).resolve().parent / name).read_bytes()

    def install_assets(self):
        for n in ASSETS:
            self.box.put(f'{LIBEXEC}/{n}', '755', self.asset(n))
        self.rep.add('STATIC', f'installed {len(ASSETS)} root-owned helper scripts under {LIBEXEC}')

    def facts(self, text: str) -> dict:
        return dict(re.findall(r'^FACT_([A-Z_0-9]+)=(.*)$', text, re.M))

    def diag(self, tag: str) -> dict:
        out = self.box.text('sh', f'{LIBEXEC}/kali-auth-diag.sh', self.user, timeout=240)
        path = self.state / f'diag-{self.id}-{tag}.txt'
        path.write_text(out)
        os.chmod(path, 0o600)
        self.rep.add('STATIC', f'diagnostic snapshot ({tag}): {path}')
        return self.facts(out)

    def account(self, verb: str, stdin: bytes | None = None) -> dict:
        r = self.box.root('python3', f'{LIBEXEC}/kali-account-state.py', verb, '--user', self.user, stdin=stdin)
        if r.returncode:
            raise RuntimeError(r.stderr.decode(errors='replace').strip() or 'account tool failed')
        return json.loads(r.stdout)

    def pam(self, secret: str) -> tuple[bool, str]:
        r = self.box.root('python3', f'{LIBEXEC}/kali-pam-check.py', '--user', self.user, stdin=secret.encode() + b'\n')
        text = (r.stdout + r.stderr).decode(errors='replace')
        return r.returncode == 0, ' '.join(re.findall(r'PAM_RESULT=(.*)', text))

    def e2e(self, variant: str) -> E2E:
        inner = ['pkexec', '/usr/bin/id', '-u']
        if variant == 'separate-agent':
            inner = ['sh', f'{LIBEXEC}/kali-ttyagent-run.sh', *inner]
        cmd = ['distrobox', 'enter', '--name', self.box.name, '--', *inner]
        return pty_e2e(cmd, self.password, user=self.user)

    def mode(self) -> str:
        t = self.box.text('sh', f'{LIBEXEC}/kali-helper-mode.sh', 'show')
        m = re.search(r'HELPER_MODE=(\w+)', t)
        return m[1] if m else 'unknown'

    def set_mode(self, mode: str) -> bool:
        r = self.box.root('sh', f'{LIBEXEC}/kali-helper-mode.sh', mode)
        if r.returncode:
            self.rep.add('FAIL', f'helper mode {mode}: ' + r.stderr.decode(errors='replace')[:200])
            return False
        self.box.wait_services(45)
        time.sleep(1.5)
        return True

    # -- flow ---------------------------------------------------------------
    def preflight(self):
        if os.geteuid() == 0:
            raise SystemExit('Run as your normal user, not root.')
        if not interactive():
            raise SystemExit('Run in an interactive terminal (a password is needed).')
        for exe in ('podman', 'distrobox'):
            if not any(os.access(Path(p) / exe, os.X_OK) for p in os.environ.get('PATH', '').split(':')):
                raise SystemExit(f'{exe} is not installed.')
        r = run(['podman', 'info', '--format', '{{.Host.Security.Rootless}}'])
        if r.stdout.decode().strip() != 'true':
            raise SystemExit('Rootless Podman is required; refusing to touch a rootful setup.')
        if run(['podman', 'container', 'exists', self.box.name]).returncode:
            raise SystemExit(f'Container {self.box.name} not found. Nothing changed.')
        self.box.start()
        if not self.box.wait_services():
            raise SystemExit('Container systemd/D-Bus/polkitd did not become ready (see --diagnose-only).')
        self.rep.add('STATIC', f'container {self.box.name} running, rootless, polkitd on the system bus')

    def ensure_packages(self):
        missing = [p for p in PACKAGES if self.box.root('dpkg-query', '-W', '-f=${Status}', p).stdout.decode().strip() != 'install ok installed']
        want = list(missing)
        if self.a.gui_agent and not any(self.box.root('test', '-x', c).returncode == 0 for c in AGENT_CANDIDATES):
            want.append('policykit-1-gnome')
        if not want:
            return
        self.rep.add('STATIC', 'installing missing container packages: ' + ' '.join(want))
        for opts in ([], ['-o', 'Acquire::ForceIPv4=true']):
            self.box.root('env', 'DEBIAN_FRONTEND=noninteractive', 'apt-get', *APT_OPTS, *opts, 'update', timeout=600)
            r = self.box.root('env', 'DEBIAN_FRONTEND=noninteractive', 'apt-get', *APT_OPTS, *opts, 'install', '-y', *want, timeout=1800)
            if r.returncode == 0:
                return
        if set(want) - {'policykit-1-gnome'}:
            raise SystemExit('Required container packages could not be installed.')
        self.rep.add('MISSING', 'policykit-1-gnome unavailable: graphical agent not installed; terminal authentication still available')

    def backup(self):
        script = ('set -e; umask 077; d=/root/workstation-auth-backup.$1; mkdir -p "$d"; '
                  'cp -a /etc/passwd /etc/shadow /etc/group /etc/gshadow "$d"/ 2>/dev/null || true; '
                  'tar -C /etc -cf "$d/pam.d.tar" pam.d 2>/dev/null || true; '
                  'dpkg-statoverride --list > "$d/statoverride.list" 2>/dev/null || true; '
                  'cp -a /etc/workstation-kali-auth.conf "$d"/ 2>/dev/null || true; '
                  'sh "$2/kali-helper-mode.sh" show > "$d/helper-mode.txt" 2>&1 || true; echo "$d"')
        r = self.box.root('sh', '-c', script, 'backup', self.id, LIBEXEC)
        if r.returncode:
            raise SystemExit('Backup failed; no changes made.')
        self.backup_dir = r.stdout.decode().strip().splitlines()[-1]
        self.rep.add('STATIC', f'backup inside container: {self.backup_dir}')

    def credential(self):
        acct = self.account('inspect')
        self.rep.add('STATIC', f"account structure: passwd-field={acct['passwd_field']} shadow-field={acct['shadow_field']} "
                     f"effective={acct['effective']} consistent={acct['consistent']}")
        if not acct['consistent']:
            res = self.account('normalise')
            self.rep.add('STATIC', f"normalised passwd field only (shadow entry preserved): "
                         f"{res['before']['effective']} -> {res['after']['effective']}")
        self.password = getpass.getpass(f'Kali container password for {self.user} (existing, or the new one to set): ')
        if not self.password:
            raise SystemExit('Empty password; nothing changed.')
        ok, text = self.pam(self.password)
        if ok and not self.a.reset_password:
            self.rep.add('PAM', 'existing container credential accepted by libpam (service polkit-1)')
            return
        if ok and self.a.reset_password:
            self.rep.add('PAM', 'credential already valid; --reset-password requested, re-provisioning the same value')
        else:
            self.rep.add('PAM', f'libpam refused the supplied credential ({text}); it will be set as the new container password')
        again = getpass.getpass('Repeat to set it as the Kali container password: ')
        if again != self.password:
            raise SystemExit('Passwords differ; nothing changed.')
        self.account('set-hash', stdin=self.password.encode() + b'\n')
        ok, text = self.pam(self.password)
        if not ok:
            raise RuntimeError(f'libpam still refuses the stored credential ({text}). This is an account-layer problem; '
                               f'see diagnostic snapshot. Backup: {self.backup_dir}')
        self.rep.add('PAM', 'libpam accepted the newly stored credential (real PAM conversation, not a hash comparison)')

    def sweep(self) -> tuple[str, str]:
        """Return (helper_mode, variant) of the first configuration that passes a real pkexec test."""
        forced = self.a.mode if self.a.mode != 'auto' else None
        current = self.mode()
        order = [(current, None)]
        for m in ('setuid', 'socket'):
            if forced and m != forced:
                continue
            if m != current:
                order.append((m, m))
        if forced and current != forced:
            order = [(forced, forced)]
        for mode, apply in order:
            if apply and not self.set_mode(apply):
                continue
            label = f'helper={mode}'
            res = self.e2e('builtin')
            self.rep.add('LIVE' if res.ok else 'FAIL',
                         f'{label} + pkexec built-in text agent: ' + ('exit 0, output "0"' if res.ok else
                         f'failed: {res.sig} (exit={res.exit_code}, prompted={res.prompted})'))
            if res.ok:
                return mode, 'builtin'
            self.last_excerpt = res.excerpt
            if mode == 'socket':
                res = self.e2e('separate-agent')
                self.rep.add('LIVE' if res.ok else 'FAIL',
                             f'{label} + separate unprivileged pkttyagent: ' + ('exit 0, output "0"' if res.ok else
                             f'failed: {res.sig} (exit={res.exit_code}, prompted={res.prompted})'))
                if res.ok:
                    return mode, 'separate-agent'
                self.last_excerpt = res.excerpt
        return 'none', 'none'

    def write_conf(self, mode: str):
        agent_bin = ''
        for c in AGENT_CANDIDATES:
            if self.box.root('test', '-x', c).returncode == 0:
                agent_bin = c
                break
        agent = 'gui' if agent_bin and self.a.gui_agent else 'none'
        conf = f'# Managed by Debian Workstation Manager V8. Read by kali-session-launch.sh.\nHELPER_MODE={mode}\nAGENT={agent}\nAGENT_BIN={agent_bin}\n'
        self.box.put(CONF, '644', conf.encode())
        self.rep.add('STATIC', f'recorded launcher configuration: helper={mode} graphical-agent={agent}')
        return agent

    def persistence(self) -> bool:
        if self.a.no_restart_check:
            self.rep.add('NOT-VERIFIED', 'persistence across container restart was skipped (--no-restart-check)')
            return True
        self.rep.add('STATIC', 'restarting the container to prove the repair persists')
        run(['podman', 'stop', '-t', '25', self.box.name], timeout=120)
        self.box.start()
        self.box.wait_services(90)
        acct = self.account('inspect')
        if acct['consistent'] and acct['usable_credential']:
            self.rep.add('STATIC', 'account structure intact after restart')
            return True
        self.rep.add('FAIL', f"account regressed after restart (effective={acct['effective']}); installing boot-time normaliser")
        unit = ('[Unit]\nDescription=Keep the container account shadow-linked (Debian Workstation Manager)\nBefore=polkit.service systemd-logind.service\n'
                '[Service]\nType=oneshot\n'
                f'ExecStart=/usr/bin/python3 {LIBEXEC}/kali-account-state.py normalise --user {self.user}\n'
                '[Install]\nWantedBy=multi-user.target\n')
        self.box.put('/etc/systemd/system/workstation-kali-account.service', '644', unit.encode())
        self.box.root('systemctl', 'daemon-reload')
        self.box.root('systemctl', 'enable', '--now', 'workstation-kali-account.service')
        run(['podman', 'stop', '-t', '25', self.box.name], timeout=120)
        self.box.start()
        self.box.wait_services(90)
        acct = self.account('inspect')
        return acct['consistent']

    def gui_test(self, agent: str):
        if agent != 'gui' or self.a.skip_gui_test or not (os.environ.get('DISPLAY') or os.environ.get('WAYLAND_DISPLAY')):
            self.rep.add('NOT-VERIFIED', 'graphical authentication dialog not tested (no display, agent unavailable or skipped)')
            return
        if input('Test the graphical password dialog now? A dialog should appear; enter the container password. [Y/n] ').strip().lower() == 'n':
            self.rep.add('NOT-VERIFIED', 'graphical authentication dialog test declined')
            return
        r = run(['distrobox', 'enter', '--no-tty', '--name', self.box.name, '--', 'sh', f'{LIBEXEC}/kali-session-launch.sh', '--',
                 'pkexec', '/usr/bin/id', '-u'], timeout=180)
        out = r.stdout.decode(errors='replace').strip().splitlines()
        if r.returncode == 0 and out and out[-1] == '0':
            self.rep.add('LIVE', 'graphical session agent: pkexec /usr/bin/id -u authenticated through the dialog (exit 0, output "0")')
        else:
            self.rep.add('FAIL', 'graphical dialog test failed: ' + sanitise(r.stderr.decode(errors='replace'), self.password)[-300:])

    def finish(self, status: str):
        path = self.state / f'report-{self.id}.txt'
        path.write_text(f'Debian Workstation Manager V8: Kali authorization repair {self.id}\nResult: {status}\n\n' + '\n'.join(self.rep.lines) + '\n')
        os.chmod(path, 0o600)
        print(f'\nReport: {path}')

    def execute(self) -> int:
        self.preflight()
        self.install_assets()
        self.ensure_packages()
        self.diag('before')
        if self.a.verify_only:
            return self.verify_only()
        if self.a.diagnose_only:
            self.finish('diagnostics only; nothing changed')
            return 0
        self.backup()
        self.credential()
        mode, variant = self.sweep()
        if mode == 'none':
            self.diag('after-failure')
            print('\nNo helper arrangement passed a real pkexec test, although libpam accepts the credential.')
            print('Last transcript excerpt (password and hashes redacted):\n' + getattr(self, 'last_excerpt', ''))
            self.finish('FAILED: credential valid in PAM, polkit helper layer still rejects; see diagnostic snapshots')
            return 1
        agent = self.write_conf(mode)
        if not self.persistence():
            self.finish('FAILED: account did not survive container restart')
            return 1
        res = self.e2e('builtin' if variant == 'builtin' else 'separate-agent')
        self.rep.add('LIVE' if res.ok else 'FAIL', 'final pkexec test after restart: ' + ('exit 0, output "0"' if res.ok else 'failed'))
        if not res.ok:
            self.finish('FAILED: final verification')
            return 1
        self.gui_test(agent)
        self.diag('after')
        if not self.a.no_menu_refresh:
            root = Path(__file__).resolve().parents[1]
            r = run(['bash', str(root / 'refresh-kali-menu.sh')], timeout=900)
            self.rep.add('STATIC' if r.returncode == 0 else 'FAIL', 'Kali menu and launchers ' + ('refreshed' if r.returncode == 0 else 'refresh failed (run setup.sh --refresh-kali-menu)'))
        self.finish(f'OK: helper={mode}, test={variant}, graphical agent={agent}')
        return 0

    def install_only(self) -> int:
        """Non-interactive part used by fresh installs: helper scripts + graphical agent package. No account changes."""
        if os.geteuid() == 0:
            raise SystemExit('Run as your normal user, not root.')
        if run(['podman', 'container', 'exists', self.box.name]).returncode:
            raise SystemExit(f'Container {self.box.name} not found.')
        self.box.start()
        if not self.box.wait_services():
            raise SystemExit('Container services not ready.')
        self.install_assets()
        self.ensure_packages()
        self.rep.add('NOT-VERIFIED', 'authorization is not repaired or tested yet: run setup.sh --repair-kali-auth in an interactive terminal')
        self.finish('assets installed only')
        return 0

    def verify_only(self) -> int:
        """Change nothing: real PAM check plus a real pkexec test of the configured arrangement."""
        self.password = getpass.getpass(f'Kali container password for {self.user}: ')
        ok, text = self.pam(self.password)
        self.rep.add('PAM' if ok else 'FAIL', 'libpam ' + ('accepted' if ok else f'refused ({text})') + ' the credential (service polkit-1)')
        mode = self.mode()
        variant = 'builtin' if mode != 'socket' else 'separate-agent'
        res = self.e2e('builtin')
        self.rep.add('LIVE' if res.ok else 'FAIL', f'helper={mode} + built-in text agent: ' + ('exit 0, output "0"' if res.ok else 'failed'))
        if not res.ok and mode == 'socket':
            res = self.e2e(variant)
            self.rep.add('LIVE' if res.ok else 'FAIL', 'helper=socket + separate pkttyagent: ' + ('exit 0, output "0"' if res.ok else 'failed'))
        self.finish('verify-only: ' + ('PASS' if res.ok else 'FAIL'))
        return 0 if res.ok else 1

    def rollback(self) -> int:
        self.preflight_light()
        target = self.a.rollback
        if target == 'latest':
            r = self.box.text('sh', '-c', 'ls -1d /root/workstation-auth-backup.* 2>/dev/null | sort | tail -1')
            target = r.strip().rsplit('.', 1)[-1]
        d = f'/root/workstation-auth-backup.{target}'
        if self.box.root('test', '-d', d).returncode:
            raise SystemExit(f'No backup {d} in the container.')
        script = ('set -e; d=$1; for f in passwd shadow group gshadow; do [ -f "$d/$f" ] && { cat "$d/$f" > /etc/$f; }; done; '
                  'sh "$2/kali-helper-mode.sh" rollback; rm -f /etc/workstation-kali-auth.conf '
                  '/etc/systemd/system/workstation-kali-account.service; systemctl daemon-reload')
        r = self.box.root('sh', '-c', script, 'rollback', d, LIBEXEC)
        print(r.stdout.decode(), r.stderr.decode(), sep='')
        print('Rollback complete.' if r.returncode == 0 else 'Rollback reported errors.')
        return r.returncode

    def preflight_light(self):
        if os.geteuid() == 0:
            raise SystemExit('Run as your normal user, not root.')
        if run(['podman', 'container', 'exists', self.box.name]).returncode:
            raise SystemExit('Container not found.')
        self.box.start()


def parse(argv=None):
    ap = argparse.ArgumentParser(description='Repair and verify Kali container Polkit authorization (V8).')
    ap.add_argument('--diagnose-only', action='store_true', help='collect the secret-free diagnostic snapshot; change nothing')
    ap.add_argument('--install-assets-only', action='store_true', help='non-interactive: install helper scripts and the graphical agent package only')
    ap.add_argument('--verify-only', action='store_true', help='real PAM + pkexec test of the current setup; change nothing')
    ap.add_argument('--mode', choices=('auto', 'setuid', 'socket'), default='auto')
    ap.add_argument('--reset-password', action='store_true')
    ap.add_argument('--no-restart-check', action='store_true')
    ap.add_argument('--no-menu-refresh', action='store_true')
    ap.add_argument('--skip-gui-test', action='store_true')
    ap.add_argument('--no-gui-agent', dest='gui_agent', action='store_false')
    ap.add_argument('--rollback', metavar='ID|latest')
    return ap.parse_args(argv)


def main(argv=None) -> int:
    a = parse(argv)
    try:
        r = Repair(a)
        if a.rollback:
            return r.rollback()
        return r.install_only() if a.install_assets_only else r.execute()
    except (RuntimeError, subprocess.TimeoutExpired) as exc:
        print(f'ERROR: {exc}', file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        print('\nInterrupted; the backup inside the container is intact (see --rollback).', file=sys.stderr)
        return 130


if __name__ == '__main__':
    raise SystemExit(main())
