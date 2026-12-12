#!/usr/bin/env python3
"""One consolidated, read-only, secret-free diagnostic for Kali GUI applications that fail to start.

Reads the launcher logs, the installed launcher, the container's authorization
and service state, and the failing applications' desktop entries/wrappers, then
prints a per-application verdict and writes the whole report (mode 600).
It never prints passwords or hashes (filtered) and never edits anything.
`--probe NAME` additionally launches NAME once through the real launcher (a window
may appear) and waits up to 25 s, so the live error is captured.
"""
from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
import time
from pathlib import Path

LIBEXEC = '/usr/local/libexec/workstation-kali'
SIGNATURES = (
    (r'Cannot open display|unable to open display|No protocol specified|cannot connect to X server|Authorization required', 'display',
     'The container could not reach your display. Start the app from a desktop session (not SSH/TTY); check DISPLAY/XAUTHORITY forwarding.'),
    (r'No authentication agent found', 'no-agent',
     'Polkit found no agent for this session. The V8 session launcher/agent is not in use: run --repair-kali-auth, then --refresh-kali-menu.'),
    (r'Not authorized|AUTHENTICATION FAILED', 'credential-or-helper',
     'Authentication was rejected. Run --verify-kali-auth; if it fails run --repair-kali-auth.'),
    (r'Error getting authority|Could not connect: No such file', 'polkitd-down',
     'polkitd is not reachable in the container (systemd/D-Bus). See the container service section.'),
    (r'SHELL variable was not found', 'shell-env', 'Invalid SHELL passed into the container (launcher shell-context problem).'),
    (r'PG::|postgres|database|msfdb|Connection refused|could not connect to server|ActiveRecord', 'database-service',
     'Metasploit needs PostgreSQL. Start it in the container (as root: systemctl start postgresql; msfdb init) - Armitage cannot work without it.'),
    (r'UnsupportedClassVersion|Java Virtual Machine|HeadlessException|java\.lang\.|NoClassDefFound', 'java',
     'Java problem (version/headless). See the java line in the container section.'),
    (r'command not found|No such file or directory|not found', 'missing-command', 'A command is missing in the container; see which-results below.'),
    (r'Permission denied|Operation not permitted', 'permission', 'Permission/capability limit (rootless container).'),
)
REDACT = ((re.compile(r'\$[0-9a-z]{1,2}\$[^\s:]+'), '<hash>'), (re.compile(r'((?:pass(?:word|wd)?|token|secret|key)=)\S+', re.I), r'\1<redacted>'))


def clean(text: str) -> str:
    for rx, rep in REDACT:
        text = rx.sub(rep, text)
    return re.sub(r'\x1b\[[0-9;?]*[A-Za-z]', '', text)


def sh(argv, timeout=60, stdin=None) -> str:
    try:
        r = subprocess.run(argv, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout,
                           **({'input': stdin} if stdin is not None else {'stdin': subprocess.DEVNULL}))
        return clean(r.stdout.decode(errors='replace'))
    except (OSError, subprocess.TimeoutExpired) as exc:
        return f'<{type(exc).__name__}: {exc}>'


def active_box() -> str:
    f = Path.home() / '.local/share/debian-workstation/active-kali-box'
    name = f.read_text().strip() if f.exists() else 'workstation-kali'
    return name if name in ('workstation-kali', 'workstation-kali-v6') else 'workstation-kali'


def latest_logs(logdir: Path) -> dict:
    newest = {}
    for log in logdir.glob('*.log') if logdir.is_dir() else []:
        try:
            text, mtime = log.read_text(errors='replace'), log.stat().st_mtime
        except OSError:
            continue
        t = re.search(r'^Target: (\S+)', text, re.M)
        if t and (t[1] not in newest or mtime > newest[t[1]][0]):
            code = re.findall(r'^Exit code: (-?\d+)', text, re.M)
            newest[t[1]] = (mtime, log, text, int(code[-1]) if code else None)
    return newest


def verdicts(text: str) -> list[tuple[str, str]]:
    return [(name, advice) for rx, name, advice in SIGNATURES if re.search(rx, text, re.I)]


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument('apps', nargs='*', help='application names to focus on (default: every app whose last launch failed, plus armitage)')
    ap.add_argument('--probe', action='store_true', help='launch each named app once through the real launcher and capture the live error')
    a = ap.parse_args()
    home = Path.home()
    state = Path(os.environ.get('XDG_STATE_HOME') or home / '.local/state') / 'debian-workstation'
    box = active_box()
    out: list[str] = []

    def section(title):
        out.append(f'\n## {title}')

    out.append(f'Kali application diagnostic {time.strftime("%Y-%m-%d %H:%M:%S")}  container={box}')
    root = lambda *c, **k: sh(['podman', 'exec', '--user', '0', box, *c], **k)

    section('HOST: installed launcher and menu')
    launcher = home / '.local/lib/debian-workstation/kali-desktop-launch.py'
    txt = launcher.read_text(errors='replace') if launcher.exists() else ''
    has_v8 = 'kali-session-launch.sh' in txt
    out.append(f'launcher present: {launcher.exists()}   V8 session-launcher support in installed launcher: {has_v8}')
    out.append('If the line above says False, the menu was not regenerated after the V8 upgrade: run bash setup.sh --refresh-kali-menu')
    entries = sorted((home / '.local/share/applications').glob('debian-kali-*.desktop'))
    out.append(f'generated Kali menu entries: {len(entries)}')

    section('CONTAINER: state')
    out.append(root('sh', '-c', 'echo "conf:"; cat /etc/workstation-kali-auth.conf 2>&1; echo; '
                    f'ls -l {LIBEXEC} 2>&1 | head -12; echo; sh {LIBEXEC}/kali-helper-mode.sh show 2>&1; echo; '
                    'for u in dbus polkit systemd-logind postgresql; do printf "%s: " $u; systemctl is-active $u.service 2>&1; done; echo; '
                    'loginctl list-sessions --no-legend --no-pager 2>&1 | head; echo; '
                    'journalctl -b --no-pager -t polkitd 2>/dev/null | grep -Ei "Registered|Unregistered|FAILED" | tail -12'))

    logs = latest_logs(state / 'launcher-logs')
    wanted = [w.lower() for w in a.apps] or ['armitage']
    failing = {t: v for t, v in logs.items() if v[3] not in (0, None) or verdicts(v[2])}
    targets = {t for t in logs if any(w in t.lower() for w in wanted)} | set(failing)

    if a.probe:
        section('PROBE (live launch, 25 s)')
        for t in sorted(targets):
            kind = 'desktop-terminal' if 'Terminal requested: True' in logs[t][2] else 'desktop'
            out.append(f'-- probing {t}')
            try:
                p = subprocess.Popen(['/usr/bin/python3', str(launcher), kind, t], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL)
                time.sleep(25)
                out.append('still running after 25 s (window may be open): launch itself worked' if p.poll() is None else f'exited with {p.returncode}')
                if p.poll() is None:
                    p.terminate()
            except OSError as exc:
                out.append(f'could not start launcher: {exc}')
        logs = latest_logs(state / 'launcher-logs')

    section('PER-APPLICATION FINDINGS')
    if not targets:
        out.append('No launcher logs found for the requested applications (no launch recorded yet). Launch the app once from the menu, then re-run, or use --probe.')
    for t in sorted(targets):
        entry = logs.get(t)
        out.append(f'\n### {Path(t).name}')
        if not entry:
            out.append('no launch log recorded')
            continue
        mtime, logfile, text, code = entry
        out.append(f'last launch: {time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(mtime))}  exit code: {code}  log: {logfile}')
        v = verdicts(text)
        if v:
            for name, advice in v:
                out.append(f'VERDICT [{name}]: {advice}')
        elif code not in (0, None):
            out.append('VERDICT [unclassified]: non-zero exit with no known signature; see the log tail below.')
        else:
            out.append('VERDICT [ok]: last launch ended with exit 0.')
        out.append('log tail:\n' + '\n'.join('    ' + l for l in clean(text).splitlines()[-18:]))
        name = Path(t).name
        out.append(root('sh', '-c', 'f=$(ls /usr/share/kali-menu/applications/"$1" /usr/share/applications/"$1" 2>/dev/null | head -1); '
                        '[ -n "$f" ] && { echo "desktop entry: $f"; grep -E "^(Name|Exec|TryExec|Terminal)=" "$f"; '
                        'cmd=$(grep -m1 "^Exec=" "$f" | sed "s/^Exec=//" | tr -d "\\"" | tr " " "\\n" | grep -Ev "^(env|sh|-c|pkexec|sudo|--.*|%.*)$" | head -1); '
                        'p=$(command -v "$cmd" 2>/dev/null); echo "resolved command: ${p:-NOT FOUND ($cmd)}"; '
                        '[ -n "$p" ] && file -b "$p" | head -1 && { head -c 3000 "$p" | grep -aE "pkexec|sudo|firefox|msf|postgres|systemctl|java" | head -12; }; }', 'x', name.replace('debian-kali-desktop-', '').replace('debian-kali-cli-', '')))

    section('CONTAINER: tools Armitage/Metasploit/Java depend on (read-only checks)')
    out.append(sh(['distrobox', 'enter', '--no-tty', '--name', box, '--', 'sh', '-c',
                   'for c in armitage msfrpcd msfconsole msfdb java pkexec; do printf "%s: " $c; command -v $c || echo missing; done; '
                   'java -version 2>&1 | head -3; echo; ls -t ~/.local/state/workstation-kali/agent-*.log 2>/dev/null | head -3 | while read f; do echo "== agent log $f"; tail -8 "$f"; done'], timeout=90))

    text = '\n'.join(out) + '\n'
    path = state / 'kali-auth' / f'apps-diag-{time.strftime("%Y%m%d-%H%M%S")}.txt'
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    path.write_text(text)
    path.chmod(0o600)
    print(text)
    print(f'Report saved (no passwords or hashes): {path}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
